import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:gal/gal.dart';
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../app/scene_builder.dart';
import '../probe/probe_controller.dart';
import '../render/palette.dart';
import '../render/scene_painter.dart';
import '../overlay/visible_camera.dart';
import 'csv_logger.dart';
import 'live_server.dart';

const String kAlbum = 'thermaLab';

/// Validate the encoded bytes that would reach the gallery, including alpha.
/// A failed GPU readback can encode as a non-empty, fully transparent PNG.
Future<Uint8List?> renderPhotoPng(Future<ui.Image> Function(double) render) async {
  for (final side in const [1280.0, 640.0]) {
    ui.Image? image;
    ui.Codec? codec;
    ui.Image? decoded;
    try {
      image = await render(side);
      final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
      if (bytes == null || bytes.lengthInBytes == 0) continue;
      final png = bytes.buffer.asUint8List(bytes.offsetInBytes, bytes.lengthInBytes);
      codec = await ui.instantiateImageCodec(png);
      decoded = (await codec.getNextFrame()).image;
      final rgba = await decoded.toByteData(format: ui.ImageByteFormat.rawRgba);
      if (rgba == null) continue;
      // Opaque photos exit at the first pixel. Black is valid, transparent is not.
      for (int i = 3; i < rgba.lengthInBytes; i += 4) {
        if (rgba.getUint8(i) != 0) return png;
      }
      debugPrint('[capture] transparent photo at $side');
    } catch (e) {
      debugPrint('[capture] photo render at $side failed: $e');
    } finally {
      decoded?.dispose();
      codec?.dispose();
      image?.dispose();
    }
  }
  return null;
}

enum _RecordingState { idle, starting, recording, stopping }

class VideoCadence {
  // Millionths of a frame. Retain fractional credit but never queue two frames.
  static const _frame = 1000000;
  int _credit = 0;

  bool take(int elapsedMicros) {
    _credit = math.min(2 * _frame - 1, _credit + elapsedMicros * 15);
    if (_credit < _frame) return false;
    _credit -= _frame;
    return true;
  }
}

Future<ByteData?> readVideoFrame(ui.Image image) async {
  try {
    return await image.toByteData(format: ui.ImageByteFormat.rawRgba);
  } finally {
    image.dispose();
  }
}

/// Photos, video recording and the live stream, all fed from the composed
/// scene so they show exactly what the viewer shows.
class CaptureService extends ChangeNotifier {
  CaptureService(this.controller, this.csv, this.camera) {
    controller.frameTick.addListener(_onFrame);
    liveServer.temperaturesPaused = () => controller.coldPreview;
    liveServer.onCommand = _onRemoteCommand;
    liveServer.csvRowsProvider = (int from) => (csv.fileName, csv.rowsFrom(from));
    liveServer.csvProvider = () async {
      final String? content = await csv.currentContent();
      final String? name = csv.fileName;
      return content == null || name == null ? null : (name, content);
    };
    _prefsLoaded = _loadStreamPreferences();
  }

  final ProbeController controller;
  final CsvLogger csv;
  final VisibleCamera camera;
  static const MethodChannel _video = MethodChannel('t2s_thermal/video');

  // Recording.
  _RecordingState _state = _RecordingState.idle;
  int _videoGeneration = 0;
  bool get recording => _state == _RecordingState.recording;
  DateTime? _recordStart;
  Size _videoSize = const Size(480, 640);
  final Stopwatch _sinceVideoFrame = Stopwatch();
  bool _videoFrameBusy = false;
  VideoCadence _cadence = VideoCadence();

  Duration get recordingDuration => _recordStart == null
      ? Duration.zero
      : DateTime.now().difference(_recordStart!);

  /// Ticks once a second while recording, for the elapsed-time badge.
  Timer? _recordTicker;

  // Live stream.
  final LiveServer liveServer = LiveServer(
    page: () => rootBundle.loadString('assets/web/index.html'),
  );
  bool get streaming => liveServer.running;

  bool get needsThermalFrames =>
      recording ||
      _state == _RecordingState.starting ||
      streaming ||
      csv.recording ||
      controller.rawCapture.accepting;
  String? streamUrl;
  late final Future<void> _prefsLoaded;
  Future<void> get preferencesLoaded => _prefsLoaded;
  bool _disposed = false;
  int _streamGeneration = 0;
  bool _startingStream = false;
  bool _pinPreferenceChanged = false;
  bool requirePin = false;
  String? streamPin;

  static String _generatePin() =>
      math.Random.secure().nextInt(1000000).toString().padLeft(6, '0');

  Future<void> setRequirePin(bool on) async {
    _pinPreferenceChanged = true;
    requirePin = on;
    streamPin = on && (streaming || _startingStream)
        ? (streamPin ?? _generatePin())
        : null;
    liveServer.setAccessPin(streamPin);
    notifyListeners();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool('streamPinEnabled', on);
  }

  void regenerateStreamPin() {
    if (!requirePin || !streaming) return;
    String next;
    do {
      next = _generatePin();
    } while (next == streamPin);
    streamPin = next;
    liveServer.setAccessPin(next);
    notifyListeners();
  }

  final Stopwatch _sinceStreamFrame = Stopwatch();
  double _streamCredit = 0;

  /// Whether viewers may control the camera from the browser.
  bool remoteControl = false;

  /// Frames per second sent to browsers.
  int streamFps = 15;

  Future<void> _loadStreamPreferences() async {
    final SharedPreferences prefs = await SharedPreferences.getInstance();
    if (_disposed) return;
    if (!_pinPreferenceChanged) {
      requirePin = prefs.getBool('streamPinEnabled') ?? false;
    }
    remoteControl = prefs.getBool('remoteControl') ?? false;
    streamFps = prefs.getInt('streamFps') ?? 15;
    notifyListeners();
  }

  Future<void> setRemoteControl(bool on) async {
    remoteControl = on;
    notifyListeners();
    final SharedPreferences prefs = await SharedPreferences.getInstance();
    await prefs.setBool('remoteControl', on);
  }

  Future<void> setStreamFps(int fps) async {
    streamFps = fps;
    notifyListeners();
    final SharedPreferences prefs = await SharedPreferences.getInstance();
    await prefs.setInt('streamFps', fps);
  }

  /// Output size for photos/video/stream: 480x640 in the image's aspect.
  Size _outputSize(SceneData data, {double longSide = 640}) {
    final double shortSide = longSide * 0.75;
    return data.aspectRatio < 1
        ? Size(shortSide, longSide)
        : Size(longSide, shortSide);
  }

  // ---------------------------------------------------------------------
  // Photo
  // ---------------------------------------------------------------------

  /// The viewer hides annotations in local captures while in pure view.
  bool pureView = false;

  /// Saves the current view to the gallery. Returns an error message or null.
  Future<String?> takePhoto() async {
    final SceneData? data = buildScene(
      controller,
      camera: camera,
      pureView: pureView,
    );
    if (data == null) return 'No image yet';
    // Render first: a permission dialog would send the app to the
    // background, where the GPU cannot rasterize.
    try {
      final png = await withSceneSnapshot(
        data,
        (snapshot) => renderPhotoPng(
          (side) =>
              renderSnapshot(snapshot, _outputSize(snapshot, longSide: side)),
        ),
      );
      if (png == null) return 'Could not render the photo';
      if (!await Gal.hasAccess(toAlbum: true) &&
          !await Gal.requestAccess(toAlbum: true)) {
        return 'No permission to save to the gallery';
      }
      await Gal.putImageBytes(
        png,
        album: kAlbum,
        name: 'thermal_${_fileStamp(data.timestamp)}',
      );
      return null;
    } catch (e) {
      return 'Photo failed: $e';
    }
  }

  // ---------------------------------------------------------------------
  // Video
  // ---------------------------------------------------------------------

  @protected
  Future<(Size, String)> prepareVideo() async {
    final data = buildScene(controller, camera: camera, pureView: pureView);
    if (data == null) throw StateError('No image yet');
    final size = _outputSize(data);
    if (!await Gal.hasAccess(toAlbum: true) &&
        !await Gal.requestAccess(toAlbum: true)) {
      throw StateError('No permission to save to the gallery');
    }
    final dir = await getTemporaryDirectory();
    return (
      size,
      '${dir.path}/thermal_${DateTime.now().microsecondsSinceEpoch}.mp4',
    );
  }

  Future<String?> startRecording() async {
    if (_disposed || _state != _RecordingState.idle) return 'Recorder busy';
    _state = _RecordingState.starting;
    final generation = ++_videoGeneration;
    try {
      final (size, path) = await prepareVideo();
      if (generation != _videoGeneration) return 'Recording cancelled';
      await _video.invokeMethod<void>('start', <String, Object>{
        'path': path,
        'width': size.width.round(),
        'height': size.height.round(),
        'fps': 15,
      });
      if (generation != _videoGeneration) {
        await _video.invokeMethod<String>('stop');
        return 'Recording cancelled';
      }
      _videoSize = size;
      _state = _RecordingState.recording;
      _recordStart = DateTime.now();
      _cadence = VideoCadence();
      _sinceVideoFrame
        ..reset()
        ..start();
      _recordTicker = Timer.periodic(
        const Duration(seconds: 1),
        (_) => notifyListeners(),
      );
      notifyListeners();
      return null;
    } catch (e) {
      return 'Recording failed: $e';
    } finally {
      if (_state == _RecordingState.starting) {
        _state = _RecordingState.idle;
        if (!_disposed) notifyListeners();
      }
    }
  }

  Future<String?> stopRecording() async {
    if (_state != _RecordingState.recording) return 'Recorder is not recording';
    _state = _RecordingState.stopping;
    final generation = ++_videoGeneration;
    _recordStart = null;
    _recordTicker?.cancel();
    _recordTicker = null;
    if (!_disposed) notifyListeners();
    try {
      final path = await _video.invokeMethod<String>('stop');
      if (path == null) return 'Recording produced no file';
      await Gal.putVideo(path, album: kAlbum);
      await File(path).delete();
      return null;
    } on PlatformException catch (e) {
      if (e.code == 'no_frames') return 'Recording produced no file';
      return 'Saving the video failed: ${e.message ?? e.code}';
    } catch (e) {
      return 'Saving the video failed: $e';
    } finally {
      if (generation == _videoGeneration) _state = _RecordingState.idle;
    }
  }

  // ---------------------------------------------------------------------
  // Live stream
  // ---------------------------------------------------------------------

  Future<String?> setStreaming(bool on) async {
    final generation = ++_streamGeneration;
    try {
      await preferencesLoaded;
      if (_disposed || generation != _streamGeneration) return null;
      _startingStream = on;
      if (on) {
        if (requirePin) streamPin ??= _generatePin();
        liveServer.setAccessPin(streamPin);
        await liveServer.start();
        if (generation != _streamGeneration) return null;
        final url = await liveServer.url();
        if (generation != _streamGeneration) return null;
        streamUrl = url;
        _sinceStreamFrame
          ..reset()
          ..start();
      } else {
        await liveServer.stop();
        if (generation != _streamGeneration) return null;
        _clearStream();
      }
      return null;
    } catch (e) {
      if (generation != _streamGeneration) return null;
      await liveServer.stop();
      if (generation == _streamGeneration) _clearStream();
      return 'Live stream failed: $e';
    } finally {
      if (!_disposed && generation == _streamGeneration) {
        _startingStream = false;
        notifyListeners();
      }
    }
  }

  void _clearStream() {
    streamUrl = null;
    streamPin = null;
    liveServer.setAccessPin(null);
  }

  // ---------------------------------------------------------------------
  // Frame fan-out
  // ---------------------------------------------------------------------

  void _onFrame() {
    if (recording && !_videoFrameBusy) {
      final elapsed = _sinceVideoFrame.elapsedMicroseconds;
      _sinceVideoFrame.reset();
      if (_cadence.take(elapsed)) unawaited(sendVideoFrame());
    }
    if (liveServer.hasViewers) {
      if (controller.coldPreview) {
        liveServer.pauseTemperatures();
        return;
      }
      // Frame credit: the camera delivers 25 fps, so a plain minimum
      // interval would round 15 fps down to every second frame (12.5).
      _streamCredit = (_streamCredit +
              _sinceStreamFrame.elapsedMicroseconds * streamFps / 1e6)
          .clamp(0.0, 2.0);
      _sinceStreamFrame
        ..reset()
        ..start();
      if (_streamCredit >= 1) {
        _streamCredit -= 1;
        _sendStreamFrame();
      }
    }
  }

  @protected
  Future<ByteData?> videoPixels() async {
    final data = buildScene(controller, camera: camera, pureView: pureView);
    if (data == null) return null;
    return readVideoFrame(await renderScene(data, _videoSize));
  }

  @visibleForTesting
  Future<void> sendVideoFrame() async {
    if (!recording || _videoFrameBusy) return;
    final generation = _videoGeneration;
    _videoFrameBusy = true;
    try {
      final rgba = await videoPixels();
      if (rgba != null && recording && generation == _videoGeneration) {
        await _video.invokeMethod<void>('frame', Uint8List.sublistView(rgba));
      }
    } catch (e) {
      debugPrint('[capture] video frame failed: $e');
    } finally {
      _videoFrameBusy = false;
    }
  }

  /// Sends the latest frame to every viewer that has drawn the previous one.
  void _sendStreamFrame() {
    final List<LiveClient> ready = liveServer.clients
        .where((LiveClient c) => c.ready)
        .toList();
    if (ready.isEmpty) return;
    final SceneData? scene = buildScene(controller, camera: camera);
    final Int16List? grid = controller.temperatureGrid();
    if (scene == null || grid == null) return;
    final Int16List temps = deltaEncodeTenths(grid, scene.sensorWidth);

    final Map<String, Object?> header = <String, Object?>{
      'w': scene.sensorWidth,
      'h': scene.sensorHeight,
      'lo': scene.scaleLow,
      'hi': scene.scaleHigh,
      'time': formatTimestamp(scene.timestamp),
      'markers': <Map<String, Object?>>[
        for (final SceneMarker m in scene.markers)
          <String, Object?>{
            'k': m.kind.name,
            'x': m.x,
            'y': m.y,
            't': m.temperature == null || m.temperature!.isNaN
                ? null
                : m.temperature,
            if (m.label != null) 'l': m.label,
          },
      ],
      'points': <int>[
        for (final MeasurePoint p in controller.measurePoints) p.id,
      ],
      'settings': controller.viewSettings(),
      'palettes': <String>[for (final Palette p in Palette.all) p.name],
      'remote': remoteControl,
      'recording': recording,
      'recordSeconds': recordingDuration.inSeconds,
      'busy': controller.busy,
      'csv': <String, Object?>{
        'enabled': csv.enabled,
        'recording': csv.recording,
        'rows': csv.rows,
        'hasData': csv.hasData,
        'downloadable': csv.downloadable,
        'log': csv.fileName,
        'tableRows': csv.tableRows,
        'interval': csv.interval,
      },
    };
    final String paletteKey =
        '${controller.palette.name}:${(controller.highlightSpan * 100).round()}';
    for (final LiveClient c in ready) {
      final Map<String, Object?> h = Map<String, Object?>.of(header);
      if (c.paletteSent != paletteKey) {
        // Colour table as 0xRRGGBB, sent once per palette change.
        h['lut'] = <int>[
          for (final int v in controller.activePalette.rgba)
            ((v & 0xFF) << 16) | (v & 0xFF00) | ((v >> 16) & 0xFF),
        ];
        c.paletteSent = paletteKey;
      }
      c.sendFrame(encodeFrame(h, temps));
    }
  }

  /// Executes a command from a browser viewer. Returns a message for it.
  Future<String?> _onRemoteCommand(Map<String, dynamic> cmd) async {
    if (!remoteControl) return 'Remote control is switched off on the phone';
    int? intArg(String k) => (cmd[k] as num?)?.round();
    final int? width = controller.frame?.width;
    final int? height = controller.frame?.height;
    (int, int)? sensorPoint() {
      final int? x = intArg('x');
      final int? y = intArg('y');
      if (x == null || y == null || width == null || height == null) {
        return null;
      }
      return (x.clamp(0, width - 1), y.clamp(0, height - 1));
    }

    switch (cmd['c']) {
      case 'shutter':
        unawaited(controller.runShutterCorrection());
        return null;
      case 'photo':
        return await takePhoto() ?? 'Photo saved on the phone';
      case 'record':
        if (recording) {
          return await stopRecording() ?? 'Video saved on the phone';
        }
        return await startRecording();
      case 'add':
        final (int, int)? p = sensorPoint();
        if (p == null) return null;
        return controller.addMeasurePoint(p.$1, p.$2) == null
            ? 'At most ${ProbeController.maxMeasurePoints} points'
            : null;
      case 'move':
      case 'remove':
        final int? id = intArg('id');
        final MeasurePoint? point = controller.measurePoints
            .where((MeasurePoint m) => m.id == id)
            .firstOrNull;
        if (point == null) return null;
        if (cmd['c'] == 'remove') {
          controller.removeMeasurePoint(point);
        } else {
          final (int, int)? p = sensorPoint();
          if (p != null) controller.moveMeasurePoint(point, p.$1, p.$2);
        }
        return null;
      case 'csv':
        if (!csv.enabled) return 'CSV logging is switched off on the phone';
        await csv.toggle();
        return csv.recording ? 'CSV logging running' : 'CSV logging paused';
      case 'csvNew':
        if (!csv.hasData) return null;
        await csv.finish();
        return 'Log closed. The next CSV recording starts a new file.';
      case 'set':
        final Object? key = cmd['k'];
        final Object? value = cmd['v'];
        if (key == 'csvEnabled' && value is bool) {
          await csv.setEnabled(value);
        } else if (key == 'csvInterval' && value is num) {
          await csv.setInterval(value.toDouble().clamp(0.2, 600));
        } else if (key is String) {
          await controller.applySetting(key, value);
        }
        return null;
    }
    return null;
  }

  String _fileStamp(DateTime t) {
    String two(int v) => v.toString().padLeft(2, '0');
    return '${t.year}${two(t.month)}${two(t.day)}_'
        '${two(t.hour)}${two(t.minute)}${two(t.second)}';
  }

  @override
  void dispose() {
    _disposed = true;
    _videoGeneration++;
    _streamGeneration++;
    controller.frameTick.removeListener(_onFrame);
    _recordTicker?.cancel();
    unawaited(liveServer.stop());
    if (recording) unawaited(stopRecording());
    super.dispose();
  }
}
