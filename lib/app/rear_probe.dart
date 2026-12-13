import 'dart:async';
import 'dart:ui' show FrameTiming, FramePhase;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../probe/probe_controller.dart';
import 'app_strings.dart';

typedef RearProbeData = Map<Object?, Object?>;

List<int> probeZoomSteps(num maximum) => [
  for (final z in [1, 3, 10])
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
  bool get mainRear => _mainRear;
  bool get busy => _busy;
  bool get low => _low;
  int? get firstMs => _first;
  int? get swapMs => _swapMs;
  String get summary => _summary;
  String get evidence => _evidence;
  String? get firstUv => _firstUv;
  String? get error => _error;
  static const releasedMessage = '已释放后摄，点双摄重试';
  static const _channel = MethodChannel('bird/rear');
  final _clock = Stopwatch()..start();
  final _history = <String>[];
  List<RearProbeData> _inventory = const [];
  RearProbeData? _info;
  RearProbeData? _lens;
  int _generation = 0, _zoom = 1;
  bool _mainRear = true, _busy = false, _low = false;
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
      notifyListeners();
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
        _first = _clock.elapsedMilliseconds - _started;
        notifyListeners();
        _log('first texture use ${_first}ms');
      } else if (call.method == 'failed' && call.arguments['texture'] == id) {
        stop('${call.arguments}');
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
    super.dispose();
  }

  Future<void> start({RearProbeData? selected, bool reduced = false}) async {
    _release();
    final token = _generation;
    _started = _clock.elapsedMilliseconds;

    _busy = true;
    _error = null;
    _summary = _evidence = '';
    _firstUv = null;
    _first = _swapMs = null;
    _zoom = 1;
    _low = reduced;
    _mainRear = true;
    notifyListeners();
    try {
      final granted = await controller.ensureCameraPermission();
      if (token != _generation) return;
      if (!granted) {
        return stop('Camera permission denied');
      }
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
      _log(
        'request $label low=$_low T2 baseline fps=${controller.fps} gaps=${controller.sequenceGaps} skip=${controller.skippedLiveRenders}',
      );
      final data = await _channel.invokeMapMethod<Object?, Object?>('start', {
        'id': _lens!['id'],
        'physical': _lens!['physical'],
        'low': _low,
      });
      if (token != _generation) return;
      if (data == null) return stop('Preview unavailable');
      _log('texture allocated $data');

      _info = Map.unmodifiable(data);
      _busy = false;
      WidgetsBinding.instance.addTimingsCallback(_timings);
      _sample(token);
      notifyListeners();
    } catch (e) {
      if (token == _generation) stop(e.toString());
    }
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
    _timer = Timer.periodic(const Duration(seconds: 1), (_) async {
      if (polling) return;
      polling = true;
      try {
        final data = await _channel.invokeMapMethod<Object?, Object?>('stats');
        if (token != _generation) return;
        if (data == null) return stop(releasedMessage);
        final now = _clock.elapsedMilliseconds;
        final n = data['frames'] as int, u = data['consumed'] as int;
        final dt = now - last;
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
        _evidence =
            'open=${data["opened"]} session=${data["configured"]} '
            'active=${data["active"] ?? "?"} mm=${data["mm"]} physical=${data["physicalResults"]} '
            'ratio=${data["ratio"]} crop=${data["crop"]} fail=${data["failures"]} lost=${data["lost"]}';
        _log(
          '$label ${_zoom}x $_summary rx=${c.framesReceived - received} gap=${c.sequenceGaps - gaps} $evidence',
        );
        if (_first == null && u > 0) {
          _first = now - _started;
          _log('first texture upper bound ${_first}ms');
        }
        if (_first == null && now - _started > 8000) {
          _log('首帧超时 $evidence');
          return stop('First frame timeout');
        }
        frames = n;
        used = u;
        gaps = c.sequenceGaps;
        ticks = t;
        skipped = c.skippedLiveRenders;
        received = c.framesReceived;
        last = now;
        notifyListeners();
      } catch (e) {
        if (token == _generation) stop(e.toString());
      } finally {
        polling = false;
      }
    });
  }

  Future<void> setZoom(int z) async {
    if (!active) return;
    final token = _generation;
    try {
      await _channel.invokeMethod<void>('zoom', z);
      if (token == _generation) {
        _zoom = z;
        _error = null;
        notifyListeners();
      }
    } catch (e) {
      if (token == _generation) {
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
    'T2 render fps / busy skips / queue gaps (interval); RGB capture / texture fps',
    'fail / lost = Camera2 totals; first = texture use; swap = submit + raster estimate',
    'AF 0 off, 1 auto, 2 macro, 3 continuous video, 4 continuous picture, 5 EDOF',
    ...inventory.map((d) => d.toString()),
    ...history.reversed,
  ].join('\n');
}

/// Diagnostics live only in the viewer. CaptureService renders its own scene.
class RearProbeView extends StatefulWidget {
  const RearProbeView({
    super.key,
    required this.probe,
    required this.turns,
    required this.controls,
    required this.thermal,
    this.onTogglePureView,
  });
  final RearProbeController probe;
  final int turns;
  final bool controls;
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
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) =>
      probe.handleLifecycleState(state);

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  Future<void> _details() async {
    final report = probe.buildReport(uiTurns: widget.turns);
    final inventory = probe.inventory;
    final lens = probe.lens;
    final low = probe.low;
    final choice = await showDialog<(RearProbeData, bool)>(
      context: context,
      builder: (ctx) => SimpleDialog(
        title: const Text('P9 · ID / physical'),
        children: [
          for (final d in inventory)
            SimpleDialogOption(
              onPressed: () => Navigator.pop(ctx, (d, low)),
              child: Text(
                "${d['id']} / ${d['physical'] ?? 'auto'}   ${d['mm']} mm  ${d['zoom'] ?? '—'}",
              ),
            ),
          if (lens != null)
            SimpleDialogOption(
              onPressed: () => Navigator.pop(ctx, (lens, !low)),
              child: Text(low ? '尝试 720p / 30' : '尝试 480p / 15'),
            ),
          TextButton(
            onPressed: () => Clipboard.setData(ClipboardData(text: report)),
            child: const Text('复制诊断记录'),
          ),
          Padding(
            padding: const EdgeInsets.all(12),
            child: Text(report, style: const TextStyle(fontSize: 11)),
          ),
        ],
      ),
    );
    if (mounted && choice != null) {
      await probe.start(selected: choice.$1, reduced: choice.$2);
    }
  }

  Widget _pip(Widget child) => GestureDetector(
    key: const ValueKey('dual-camera-pip'),
    behavior: HitTestBehavior.opaque,
    onTap: probe.swap,
    child: IgnorePointer(child: child),
  );

  Widget _preview(RearProbeData data) {
    final texture = Center(
      // SurfaceTexture UVs already orient the Camera2 pixels in
      // the locked portrait display. Only transpose the layout
      // dimensions for sideways sensors. UI turns affect controls.
      child: AspectRatio(
        aspectRatio: (data['turns'] as int).isOdd
            ? (data['height'] as int) / (data['width'] as int)
            : (data['width'] as int) / (data['height'] as int),
        child: Texture(textureId: data['texture'] as int),
      ),
    );
    return Align(
      alignment: Alignment.topRight,
      child: FractionallySizedBox(
        widthFactor: probe.rearMain ? 1 : .32,
        heightFactor: probe.rearMain ? 1 : .32,
        child: probe.firstMs == null
            ? IgnorePointer(child: texture)
            : probe.rearMain
            ? GestureDetector(
                behavior: HitTestBehavior.opaque,
                onDoubleTap: widget.onTogglePureView,
                child: texture,
              )
            : _pip(texture),
      ),
    );
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: probe,
    builder: (context, _) => Stack(
      fit: StackFit.expand,
      children: [
        if (!probe.rearMain) widget.thermal,
        if (probe.info case final data?) _preview(data),
        if (probe.rearMain)
          Align(
            alignment: Alignment.topRight,
            child: FractionallySizedBox(
              widthFactor: .32,
              heightFactor: .32,
              child: _pip(widget.thermal),
            ),
          ),
        // Never depend on ordinary controls: they can disappear in pure view
        // or when the user removes both shortcuts during a session.
        if (probe.running || probe.error != null) _bar(AppStrings.of(context)),
      ],
    ),
  );

  Widget _bar(AppStrings l) {
    final data = probe.info;
    final error = probe.error;
    return Align(
      alignment: Alignment.bottomLeft,
      child: RotatedBox(
        quarterTurns: widget.turns,
        child: ColoredBox(
          color: Colors.black87,
          child: FittedBox(
            fit: BoxFit.scaleDown,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (error != null)
                  ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 320),
                    child: Text(
                      l.text(
                        error == RearProbeController.releasedMessage
                            ? 'Rear camera released. Tap Dual to retry.'
                            : error,
                      ),
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(color: Colors.white),
                    ),
                  ),
                if (data != null)
                  Text(
                    '${probe.summary}\n${probe.label}  ${l.text("First")} ${probe.firstMs ?? "—"} / ${l.text("Swap")} ${probe.swapMs ?? "—"} ms · ${l.text("Thermal recording only")}',
                    style: const TextStyle(color: Colors.white, fontSize: 11),
                  ),
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (probe.busy)
                      TextButton(
                        key: const ValueKey('dual-camera-close'),
                        onPressed: () => probe.stop(),
                        child: Text(l.text('Cancel')),
                      )
                    else if (probe.active)
                      IconButton(
                        key: const ValueKey('dual-camera-close'),
                        tooltip: l.text('Close dual camera'),
                        onPressed: () => probe.stop(),
                        icon: const Icon(Icons.close),
                      ),
                    if (error != null && !probe.running)
                      IconButton(
                        tooltip: l.text('Dismiss'),
                        onPressed: probe.clearError,
                        icon: const Icon(Icons.close),
                      ),
                    if (data != null) ...[
                      IconButton(
                        tooltip: l.text('Swap views'),
                        onPressed: probe.firstMs == null ? null : probe.swap,
                        icon: const Icon(Icons.swap_horiz),
                      ),
                      for (final z in probeZoomSteps(data['max'] as num))
                        TextButton(
                          onPressed: z == probe.zoom
                              ? null
                              : () => probe.setZoom(z),
                          child: Text(
                            '$z×${z == 1 ? "" : data["mode"]}',
                            style: TextStyle(
                              color: z == probe.zoom ? Colors.amber : null,
                            ),
                          ),
                        ),
                    ],
                    if (probe.running || probe.inventory.isNotEmpty)
                      IconButton(
                        onPressed: _details,
                        icon: const Icon(Icons.info_outline),
                      ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
