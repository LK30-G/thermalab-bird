import 'dart:async';
import 'dart:ui' show FrameTiming, FramePhase;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../probe/probe_controller.dart';

typedef _Data = Map<Object?, Object?>;

List<int> probeZoomSteps(num maximum) => [
  for (final z in [1, 3, 10])
    if (z <= maximum) z,
];

/// Diagnostics live only in the viewer. CaptureService renders its own scene.
class RearProbeView extends StatefulWidget {
  const RearProbeView({
    super.key,
    required this.controller,
    required this.turns,
    required this.controls,
    required this.thermal,
  });
  final ProbeController controller;
  final int turns;
  final bool controls;
  final Widget thermal;

  @override
  State<RearProbeView> createState() => _RearProbeViewState();
}

class _RearProbeViewState extends State<RearProbeView>
    with WidgetsBindingObserver {
  static const channel = MethodChannel('bird/rear');
  final clock = Stopwatch()..start();
  final history = <String>[];
  final inventory = <_Data>[];
  _Data? info;
  _Data? lens;
  int generation = 0, zoom = 1;
  bool mainRear = true, busy = false, low = false;
  int? first, swap;
  int started = 0;
  final swaps = <int, int>{};

  void _timings(List<FrameTiming> timings) {
    for (final timing in timings) {
      final submit = swaps.remove(timing.frameNumber);
      if (submit == null) continue;
      final raster =
          timing.timestampInMicroseconds(FramePhase.rasterFinish) -
          timing.timestampInMicroseconds(FramePhase.buildFinish);
      setState(() => swap = ((submit + raster) / 1000).round());
      _log('swap raster estimate ${swap}ms');
    }
  }

  Timer? timer;
  String summary = '';
  String evidence = '';
  String? firstUv;
  String? error;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    channel.setMethodCallHandler((call) async {
      if (!mounted || info == null) return;
      final id = info!['texture'];
      if (call.method == 'first' && call.arguments == id && first == null) {
        setState(() => first = clock.elapsedMilliseconds - started);
        _log('first texture use ${first}ms');
      } else if (call.method == 'failed' && call.arguments['texture'] == id) {
        _stop('${call.arguments}');
      }
    });
  }

  void _log(String line) {
    final message = '${clock.elapsedMilliseconds}ms $line';
    debugPrint('[P9] $message');
    history.add(message);
    if (history.length > 120) history.removeAt(0);
  }

  void _release() {
    generation++;
    if (timer != null) WidgetsBinding.instance.removeTimingsCallback(_timings);
    timer?.cancel();
    timer = null;
    swaps.clear();
    if (info != null || busy) {
      unawaited(channel.invokeMethod<void>('stop').catchError((Object _) {}));
    }
    info = null;
    busy = false;
  }

  void _stop([String? reason]) {
    _log(reason ?? 'stop');
    setState(() {
      _release();
      error = reason;
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if ((state == AppLifecycleState.paused ||
            state == AppLifecycleState.hidden) &&
        (busy || info != null)) {
      _stop('已释放后摄，点 P9 重试');
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    channel.setMethodCallHandler(null);
    _release();
    super.dispose();
  }

  Future<void> _start({_Data? selected, bool reduced = false}) async {
    _release();
    final token = generation;
    started = clock.elapsedMilliseconds;
    setState(() {
      busy = true;
      error = null;
      summary = evidence = '';
      firstUv = null;
      first = swap = null;
      zoom = 1;
      low = reduced;
      mainRear = true;
    });
    try {
      if (!await widget.controller.ensureCameraPermission()) {
        throw StateError('请授权相机');
      }
      if (token != generation) return;
      final devices = await channel.invokeListMethod<_Data>('list');
      if (token != generation) return;
      inventory
        ..clear()
        ..addAll(devices ?? []);
      if (inventory.isEmpty) throw StateError('无可用后摄');
      lens =
          selected ??
          inventory.firstWhere(
            (e) => e['logical'] == true && e['physical'] == null,
            orElse: () => inventory.first,
          );
      _log(
        'request $label low=$low T2 baseline fps=${widget.controller.fps} gaps=${widget.controller.sequenceGaps} skip=${widget.controller.skippedLiveRenders}',
      );
      final data = await channel.invokeMapMethod<Object?, Object?>('start', {
        'id': lens!['id'],
        'physical': lens!['physical'],
        'low': low,
      });
      if (token != generation) return;
      if (data == null) throw StateError('无预览');
      _log('texture allocated $data');
      setState(() {
        info = data;
        busy = false;
      });
      WidgetsBinding.instance.addTimingsCallback(_timings);
      _sample(token);
    } catch (e) {
      if (token == generation) _stop(e.toString());
    }
  }

  String get label => "${lens?['id']}/${lens?['physical'] ?? 'auto'}";

  void _sample(int token) {
    final c = widget.controller;
    int last = clock.elapsedMilliseconds,
        frames = 0,
        used = 0,
        ticks = c.frameTick.value,
        received = c.framesReceived,
        gaps = c.sequenceGaps,
        skipped = c.skippedLiveRenders;
    bool polling = false;
    timer = Timer.periodic(const Duration(seconds: 1), (_) async {
      if (polling) return;
      polling = true;
      try {
        final data = await channel.invokeMapMethod<Object?, Object?>('stats');
        if (token != generation) return;
        if (data == null) return _stop('后摄已释放');
        final now = clock.elapsedMilliseconds;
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
        summary =
            'T2 ${fps(t - ticks)} skip ${c.skippedLiveRenders - skipped}  RGB ${fps(n - frames)}/${fps(u - used)}  ${parallel ? "并行" : "—"}';
        firstUv ??= data['uv'] as String?;
        evidence =
            'open=${data["opened"]} session=${data["configured"]} '
            'active=${data["active"] ?? "?"} mm=${data["mm"]} physical=${data["physicalResults"]} '
            'ratio=${data["ratio"]} crop=${data["crop"]} fail=${data["failures"]} lost=${data["lost"]}';
        _log(
          '$label ${zoom}x $summary rx=${c.framesReceived - received} gap=${c.sequenceGaps - gaps} $evidence',
        );
        if (first == null && u > 0) {
          first = now - started;
          _log('first texture upper bound ${first}ms');
        }
        if (first == null && now - started > 8000) {
          return _stop('首帧超时 $evidence');
        }
        frames = n;
        used = u;
        gaps = c.sequenceGaps;
        ticks = t;
        skipped = c.skippedLiveRenders;
        received = c.framesReceived;
        last = now;
        setState(() {});
      } catch (e) {
        if (token == generation) _stop(e.toString());
      } finally {
        polling = false;
      }
    });
  }

  Future<void> _zoom(int z) async {
    final token = generation;
    try {
      await channel.invokeMethod<void>('zoom', z);
      if (token == generation) {
        setState(() {
          zoom = z;
          error = null;
        });
      }
    } catch (e) {
      if (token == generation) {
        _log(e.toString());
        setState(() => error = e.toString());
      }
    }
  }

  void _swap() {
    final token = generation;
    final before = clock.elapsedMicroseconds;
    setState(() => mainRear = !mainRear);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (token != generation) return;
      final elapsed = clock.elapsedMicroseconds - before;
      final frame =
          WidgetsBinding.instance.platformDispatcher.frameData.frameNumber;
      if (swaps.length >= 12) swaps.remove(swaps.keys.first);
      swaps[frame] = elapsed;
      _log('swap submit ${elapsed}us rear=$mainRear');
    });
  }

  Future<void> _details() async {
    final report = [
      'P9 $label $info uiTurns=${widget.turns} firstUV=$firstUv',
      'T2 render fps / busy skips / queue gaps (interval); RGB capture / texture fps',
      'fail / lost = Camera2 totals; first = texture use; swap = submit + raster estimate',
      'AF 0 off, 1 auto, 2 macro, 3 continuous video, 4 continuous picture, 5 EDOF',
      ...inventory.map((d) => d.toString()),
      ...history.reversed,
    ].join('\n');
    final choice = await showDialog<(_Data, bool)>(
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
              onPressed: () => Navigator.pop(ctx, (lens!, !low)),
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
      await _start(selected: choice.$1, reduced: choice.$2);
    }
  }

  @override
  Widget build(BuildContext context) {
    final data = info;
    final active = data != null;
    final rearMain = active && mainRear && first != null;
    return Stack(
      fit: StackFit.expand,
      children: [
        if (!rearMain) widget.thermal,
        if (active) ...[
          Align(
            alignment: Alignment.topRight,
            child: FractionallySizedBox(
              widthFactor: rearMain ? 1 : .32,
              heightFactor: rearMain ? 1 : .32,
              alignment: Alignment.center,
              child: Center(
                // SurfaceTexture UVs already orient the Camera2 pixels in
                // the locked portrait display. Only transpose the layout
                // dimensions for sideways sensors. UI turns affect controls.
                child: AspectRatio(
                  aspectRatio: (data['turns'] as int).isOdd
                      ? (data['height'] as int) / (data['width'] as int)
                      : (data['width'] as int) / (data['height'] as int),
                  child: Texture(textureId: data['texture'] as int),
                ),
              ),
            ),
          ),
          if (rearMain)
            Align(
              alignment: Alignment.topRight,
              child: FractionallySizedBox(
                widthFactor: .32,
                heightFactor: .32,
                child: IgnorePointer(child: widget.thermal),
              ),
            ),
        ],
        if (widget.controls || active || busy)
          Align(
            alignment: Alignment.bottomLeft,
            child: RotatedBox(
              quarterTurns: widget.turns,
              child: ColoredBox(
                color: Colors.black87,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    if (error != null)
                      Text(
                        error!,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                      ),
                    if (active)
                      Text(
                        '$summary\n$label  首帧 ${first ?? "—"} / 交换 ${swap ?? "—"} ms · 仅录热像',
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 11,
                        ),
                      ),
                    FittedBox(
                      fit: BoxFit.scaleDown,
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          TextButton(
                            onPressed: active || busy
                                ? () => _stop()
                                : () => _start(),
                            child: Text(
                              busy
                                  ? '取消'
                                  : active
                                  ? '关'
                                  : 'P9',
                            ),
                          ),
                          if (active) ...[
                            IconButton(
                              onPressed: _swap,
                              icon: const Icon(Icons.swap_horiz),
                            ),
                            for (final z in probeZoomSteps(data['max'] as num))
                              TextButton(
                                onPressed: z == zoom ? null : () => _zoom(z),
                                child: Text(
                                  '$z×${z == 1 ? "" : data["mode"]}',
                                  style: TextStyle(
                                    color: z == zoom ? Colors.amber : null,
                                  ),
                                ),
                              ),
                          ],
                          if (!busy && inventory.isNotEmpty)
                            IconButton(
                              onPressed: _details,
                              icon: const Icon(Icons.info_outline),
                            ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
      ],
    );
  }
}
