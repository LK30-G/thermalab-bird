import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_ffi_uvc/flutter_ffi_uvc.dart';
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../app/app_strings.dart';
import '../app/theme_color.dart';
import '../app/quick_actions.dart';
import '../capture/raw_capture.dart';
import '../render/display_meter.dart';
import '../render/focus_assist_meter.dart';
import '../render/palette.dart';
import '../render/scene_layout.dart';
import '../render/thermal_enhance.dart';
import '../t2s/camera_catalog.dart';
import '../t2s/flat_field.dart';
import '../t2s/shutter_correction.dart';
import '../t2s/t2s_commands.dart';
import '../t2s/t2s_frame.dart';
import '../t2s/temperature_model.dart';
import '../t2s/tiny1c_commands.dart';
import 'probe_diagnostics.dart';
import 't2_cold_guard.dart';
import 't2_cold_recoverer.dart';

/// USB IDs of cameras known to be T2S+ V2 units.
final Set<String> kKnownV2UsbIds = <String>{
  for (final KnownCamera c in kKnownCameras)
    if (c.revision == HardwareRevision.v2) c.usbId,
};

int gravityAngleToUiTurns(int angle, int currentTurns) {
  if ((angle >= 330 && angle <= 359) || (angle >= 0 && angle <= 30)) {
    return 0;
  }
  if (angle >= 60 && angle <= 120) return 3;
  if (angle >= 150 && angle <= 210) return 2;
  if (angle >= 240 && angle <= 300) return 1;
  return currentTurns;
}

enum ScreenOrientationMode {
  auto,
  landscape,
  portrait;

  static ScreenOrientationMode parse(Object? value) =>
      values.firstWhere((mode) => mode.name == value, orElse: () => auto);

  List<DeviceOrientation> get orientations => [
    if (this != landscape) ...[
      DeviceOrientation.portraitUp,
      DeviceOrientation.portraitDown,
    ],
    if (this != portrait) ...[
      DeviceOrientation.landscapeLeft,
      DeviceOrientation.landscapeRight,
    ],
  ];
}

enum DisplaySource { temperature, correctedCounts, rawCounts }

String usbId(int vendorId, int productId) =>
    '${vendorId.toRadixString(16).padLeft(4, '0')}:'
    '${productId.toRadixString(16).padLeft(4, '0')}';

/// Statistics of one processed frame.
class FrameStats {
  const FrameStats({
    required this.minCount,
    required this.maxCount,
    required this.meanCount,
    required this.stdDev,
    required this.centerCount,
    required this.minTemp,
    required this.maxTemp,
    required this.centerTemp,
    required this.centerTempAlt,
    required this.pointTempAlt,
    required this.pointCount,
    required this.pointTemp,
    required this.hottest,
    required this.coldest,
    required this.nanCount,
    required this.scaleLow,
    required this.scaleHigh,
  });

  final int minCount;
  final int maxCount;
  final double meanCount;
  final double stdDev;
  final int centerCount;
  final double minTemp;
  final double maxTemp;
  final double centerTemp;

  /// Same spots evaluated with the other [ShutterSource], for comparison.
  final double centerTempAlt;
  final double? pointTempAlt;
  final int? pointCount;
  final double? pointTemp;
  final (int, int) hottest;
  final (int, int) coldest;
  final int nanCount;
  final double scaleLow;
  final double scaleHigh;
}

enum _UsbStart { started, failed, retryable }

class ProbeController extends ChangeNotifier {
  static const Duration defaultStallTimeout = Duration(seconds: 2);
  static const Duration defaultCalibrationTimeout = Duration(seconds: 6);
  static const int maxConsecutiveStreamErrors = 10;

  ProbeController({
    UvcCamera? camera,
    this.cameraFactory = UvcCamera.new,
    RawCapture? rawCapture,
    SharePlus? share,
    DateTime Function()? now,
    Duration Function()? monotonic,
    this.decodePixels = _decodePixels,
    this.backgroundReleaseDelay = const Duration(seconds: 3),
    this.usbResetDelay = const Duration(milliseconds: 400),
    Duration stallTimeout = defaultStallTimeout,
    Duration calibrationTimeout = defaultCalibrationTimeout,
    Duration rawModeDelay = const Duration(milliseconds: 500),
    Duration settleDelay = const Duration(milliseconds: 1500),
    Duration calibrationPollStep = const Duration(milliseconds: 100),
    Duration shutterKeepAliveDelay = const Duration(milliseconds: 400),
    Duration shutterSettleTimeout = const Duration(seconds: 8),
    Duration shutterCollectTimeout = const Duration(seconds: 5),
  }) : _monotonic = monotonic,
       _now = now ?? DateTime.now,
       _stallTimeout = stallTimeout,
       _calibrationTimeout = calibrationTimeout,
       _rawModeDelay = rawModeDelay,
       _settleDelay = settleDelay,
       _calibrationPollStep = calibrationPollStep,
       _shutterKeepAliveDelay = shutterKeepAliveDelay,
       _shutterSettleTimeout = shutterSettleTimeout,
       _shutterCollectTimeout = shutterCollectTimeout,
       rawCapture = rawCapture ?? RawCapture(),
       _ownsCamera = camera == null,
       _camera = camera ?? cameraFactory(),
       _share = share ?? SharePlus.instance {
    if (Platform.isAndroid) unawaited(_listenForOrientation());
    _listenToCamera();
    this.rawCapture.addListener(_rawChanged);
  }

  final RawCapture rawCapture;
  bool get canCaptureRaw =>
      streaming &&
      !busy &&
      !_rawModeFailed &&
      !streamStalled &&
      frame != null &&
      !pollingPaused;

  bool startRaw({required bool sequence}) =>
      rawCapture.start(connected: canCaptureRaw, sequence: sequence);

  void _rawChanged() {
    if (!rawCapture.busy) {
      final result = rawCapture.last;
      log(
        rawCapture.error != null
            ? 'RAW failed: ${rawCapture.error}'
            : 'RAW ${result?.path} (${result?.count} frames)',
      );
    }
  }

  void _listenToCamera() {
    final source = _camera;
    _deviceEventsSub = source.deviceEvents.listen((UvcDeviceEvent event) {
      if (_disposed || source != _camera) return;
      log(
        'USB ${event.type.name}: ${event.device.displayName} '
        '(${usbId(event.device.vendorId, event.device.productId)})',
      );
      // Reset can generate its own detach/attach pair. Its rescan owns both.
      if (_pendingReset != null) return;
      if (event.type == UvcDeviceEventType.detached &&
          event.device.deviceId == device?.deviceId) {
        unawaited(_disconnect(keepLog: true));
        refreshDevices();
      } else if (event.type == UvcDeviceEventType.attached && !streaming) {
        // A slow re-enumeration can arrive after the reset rescan. Allow
        // opening the returned device, but never chain resets via broadcasts.
        final previous = _lastReset;
        final retry = previous != null && _sameModel(previous, event.device);
        unawaited(_scanAndConnect(2, allowReset: !retry));
      } else {
        refreshDevices();
      }
    });
    _streamErrorSub = source.streamErrors.listen((UvcStreamError e) {
      if (_disposed || source != _camera) return;
      final StreamErrorClassification classified = _streamErrorClassifier
          .classify(e.message);
      log(classified.logMessage);
      if (!streaming) return;
      if (classified.isFatal ||
          (!classified.isWarmupTransient &&
              ++_consecutiveStreamErrors >= maxConsecutiveStreamErrors)) {
        log('Fatal stream error, disconnecting: ${e.message}');
        unawaited(
          _disconnect(keepLog: true, finalStatus: 'Camera stream lost'),
        );
      }
    });
  }

  final DateTime Function() _now;
  final Duration backgroundReleaseDelay;
  final Duration usbResetDelay;
  final Duration _stallTimeout;
  final Duration _calibrationTimeout;
  final Duration _rawModeDelay;
  final Duration _settleDelay;
  final Duration _calibrationPollStep;
  final Duration _shutterKeepAliveDelay;
  final Duration _shutterSettleTimeout;
  final Duration _shutterCollectTimeout;
  bool streamStalled = false;
  DateTime? _streamStartedAt;
  final Duration Function()? _monotonic;
  Duration get _elapsed => _monotonic?.call() ?? _connectedFor.elapsed;
  Duration? _delivered, _decoded, _published;
  Duration _grace = Duration.zero;
  bool _heldColdFrame = false;
  Duration? _sourceTime;
  DateTime? lastPublishedAt;
  int _source = 0, _publishedSource = 0;
  final Future<ui.Image> Function(Uint8List, int, int) decodePixels;

  static Future<ui.Image> _decodePixels(Uint8List bytes, int w, int h) async {
    final buffer = await ui.ImmutableBuffer.fromUint8List(bytes);
    ui.ImageDescriptor? descriptor;
    ui.Codec? codec;
    try {
      descriptor = ui.ImageDescriptor.raw(
        buffer,
        width: w,
        height: h,
        pixelFormat: ui.PixelFormat.rgba8888,
      );
      codec = await descriptor.instantiateCodec();
      return (await codec.getNextFrame()).image;
    } finally {
      codec?.dispose();
      descriptor?.dispose();
      buffer.dispose();
    }
  }

  int _consecutiveStreamErrors = 0;
  String? calibrationError;
  bool _rawModeFailed = false;
  // The UVC backend has one shared handle. A late open/start must finish
  // releasing it before the next generation opens a different device.
  Future<void>? _pendingStart;
  Future<void>? _pendingTeardown;
  int _connectGen = 0;
  bool _isCurrent(int gen) => !_disposed && _connectGen == gen;

  @override
  void notifyListeners() {
    if (!_disposed) super.notifyListeners();
  }

  final UvcCamera Function() cameraFactory;
  UvcCamera _camera;
  bool _ownsCamera;
  bool _previewStarted = false;
  final SharePlus _share;
  StreamSubscription<UvcDeviceEvent>? _deviceEventsSub;
  StreamSubscription<UvcStreamError>? _streamErrorSub;

  // Connection state.
  List<UvcUsbDevice> devices = <UvcUsbDevice>[];
  UvcUsbDevice? device;
  List<UvcCameraMode> modes = <UvcCameraMode>[];
  UvcCameraMode? mode;
  bool get streaming => _streamStartedAt != null;
  Completer<void>? _resumeCalibration;
  bool _pollingPaused = false;
  bool get pollingPaused => _pollingPaused;
  bool _background = false;
  Timer? _bgReleaseTimer;
  bool _releasedForBackground = false;
  bool _manuallyDisconnected = false;
  Future<UvcUsbDevice?>? _pendingReset;
  UvcUsbDevice? _lastReset;
  bool _skipGap = false;

  void updateLifecycle(ui.AppLifecycleState? state, {required bool active}) {
    if (_disposed) return;
    if (state == ui.AppLifecycleState.resumed && _background) {
      _background = false;
      if (_releasedForBackground) {
        unawaited(_resumeReleasedUsb(_connectGen));
      } else if (streaming && device != null) {
        unawaited(_checkResumedUsb(_connectGen));
      }
    }
    if (state == ui.AppLifecycleState.hidden ||
        state == ui.AppLifecycleState.paused) {
      _background = true;
    }
    final pause = _background && !active;
    if (pause == pollingPaused) return;
    _bgReleaseTimer?.cancel();
    _bgReleaseTimer = null;
    _pollingPaused = pause;
    if (pause) {
      _bgReleaseTimer = Timer(backgroundReleaseDelay, _releaseIdleUsb);
      _interruptColdPreview();
      _pollTimer?.cancel();
      _pollTimer = null;
      _invalidateRender();
    } else if (streaming) {
      // Keep the previous exposure and duplicate filter. Background time
      // must not count as a delivery gap or an exposure integration step.
      _resumeCalibration?.complete();
      _resumeCalibration = null;
      _skipGap = true;
      _resumePolling();
      _poll();
    }
  }

  Future<void> _releaseIdleUsb() async {
    _bgReleaseTimer = null;
    if (_disposed ||
        !_background ||
        !pollingPaused ||
        _releasedForBackground ||
        _manuallyDisconnected) {
      return;
    }
    if (!streaming &&
        !busy &&
        !_previewStarted &&
        _pendingStart == null &&
        _camera.openedDeviceId == null) {
      return;
    }

    _releasedForBackground = true;
    _usbRetry?.cancel();
    _connectGen++;
    busy = false;
    await _disconnectInternal(
      keepLog: true,
      finalStatus: 'Paused in background',
      preserveSession: true,
    );
  }

  Future<void> _resumeReleasedUsb(int gen) async {
    await _pendingTeardown;
    // A cancelled open may finish after close and release its own late fd.
    if (_pendingStart != null) await _pendingStart;
    if (_pendingReset != null) await _pendingReset;
    if (!_isCurrent(gen) || _background || !_releasedForBackground) return;
    status = 'Not connected';
    await autoConnect();
    // connect() consumes the flag when a camera is found.
    if (_isCurrent(gen) && !_background) _releasedForBackground = false;
  }

  // A suspended Android process may miss the detach broadcast.
  Future<void> _checkResumedUsb(int gen) async {
    try {
      final found = await _camera.listUsbDevices();
      if (!_isCurrent(gen) ||
          _background ||
          !streaming ||
          found.any((d) => d.deviceId == device?.deviceId)) {
        return;
      }
      await _disconnect(keepLog: true, finalStatus: 'Camera stream lost');
      if (_isCurrent(gen + 1) && !_background) await autoConnect();
    } catch (error) {
      if (_isCurrent(gen)) log('USB resume check failed: $error');
    }
  }

  bool busy = false;
  String status = 'Not connected';

  ScreenOrientationMode orientationMode = ScreenOrientationMode.auto;
  List<QuickAction> quickActions = QuickAction.defaults;
  QuickAction primaryToolbarAction = QuickAction.defaultPrimaryAction;
  AppLanguage appLanguage = AppLanguage.system;

  static const _orientation = EventChannel('t2s_thermal/orientation');
  static const _orientationControl = MethodChannel('t2s_thermal/orientation');
  bool _listeningForOrientation = false;
  int _deviceUiTurns = 0;
  int _lastLandscapeTurns = 1;
  int _lastPortraitTurns = 0;

  int get deviceUiTurns => _deviceUiTurns;
  set deviceUiTurns(int turns) {
    _deviceUiTurns = turns;
    if (turns.isEven) {
      _lastPortraitTurns = turns;
    } else {
      _lastLandscapeTurns = turns;
    }
  }

  int get effectiveUiTurns => switch (orientationMode) {
    ScreenOrientationMode.portrait => _lastPortraitTurns,
    ScreenOrientationMode.landscape => _lastLandscapeTurns,
    ScreenOrientationMode.auto => deviceUiTurns,
  };

  Future<void> _listenForOrientation() async {
    _listeningForOrientation = true;
    // Activate explicitly so a missing native implementation is silent.
    _orientation.binaryMessenger.setMessageHandler(_orientation.name, (
      data,
    ) async {
      if (data != null && _listeningForOrientation) {
        final turns = _orientation.codec.decodeEnvelope(data);
        if (turns is int && turns >= 0 && turns <= 3) {
          final previous = effectiveUiTurns;
          deviceUiTurns = turns;
          if (effectiveUiTurns != previous) notifyListeners();
        }
      }
      return null;
    });
    try {
      await _orientationControl.invokeMethod<void>('listen');
    } on MissingPluginException {
      _stopOrientationMessages();
    }
  }

  void _stopOrientationMessages() {
    _listeningForOrientation = false;
    _orientation.binaryMessenger.setMessageHandler(_orientation.name, null);
  }

  Future<void> _cancelOrientation() async {
    _stopOrientationMessages();
    try {
      await _orientationControl.invokeMethod<void>('cancel');
    } on MissingPluginException {
      // The native channel is unavailable.
    }
  }

  Future<void> applyViewerOrientation() =>
      SystemChrome.setPreferredOrientations(const [
        DeviceOrientation.portraitUp,
      ]);

  Future<void> applySecondaryPageOrientation() =>
      SystemChrome.setPreferredOrientations(orientationMode.orientations);

  Future<void> setOrientationMode(
    ScreenOrientationMode value, {
    bool secondaryPage = false,
  }) async {
    orientationMode = value;
    final applying = secondaryPage ? applySecondaryPageOrientation() : null;
    notifyListeners();
    final SharedPreferences prefs = await SharedPreferences.getInstance();
    await prefs.setString('orientationMode', value.name);
    await applying;
  }

  Future<void> setQuickActions(Iterable<QuickAction> value) async {
    final List<String> keys = QuickAction.encode(value);
    quickActions = QuickAction.decode(keys);
    notifyListeners();
    final SharedPreferences prefs = await SharedPreferences.getInstance();
    await prefs.setStringList('quickActions', keys);
  }

  Future<void> setPrimaryToolbarAction(QuickAction value) async {
    primaryToolbarAction = value;
    notifyListeners();
    final SharedPreferences prefs = await SharedPreferences.getInstance();
    await prefs.setString('primaryToolbarAction', value.name);
  }

  Future<void> setAppLanguage(AppLanguage value) async {
    appLanguage = value;
    if (!_disposed) appThemeTick.value = (appLanguage, nightUi, themeColor);
    notifyListeners();
    final SharedPreferences prefs = await SharedPreferences.getInstance();
    await prefs.setString('appLanguage', value.name);
  }

  // Processing state.
  // Wall measurements (2026-11-06): with the closed shutter anchored at the
  // model level, taking the shutter temperature from the sensor reads about
  // 5 °C above the shutter register, matching the vendor app.
  ModelSettings settings = const ModelSettings(
    revision: HardwareRevision.v2,
    shutterSource: ShutterSource.fpa,
  );
  DisplaySource displaySource = DisplaySource.temperature;
  Palette _palette = Palette.iron;
  Palette get palette => _palette;

  double _highlightSpan = 0.0;
  double get highlightSpan => _highlightSpan;
  double _lastHighlightSpan = 0.20;
  final Map<(String, int), Palette> _highlightPalettes = {};
  int _lutLoadGen = 0;
  bool _disposed = false;

  Palette get activePalette {
    if (highlightSpan <= 0) return palette;
    final key = (palette.name, (highlightSpan * 100).round());
    return _highlightPalettes.putIfAbsent(
      key,
      () => palette.withHighlight(key.$2 / 100.0),
    );
  }

  static double _normalizeHighlightSpan(double value) =>
      !value.isFinite || value <= 0
      ? 0.0
      : (value.clamp(0.05, 0.40) * 100).round() / 100.0;

  /// Clockwise quarter turns applied to the displayed image.
  int quarterTurns = 1;

  /// Smallest temperature span the colour scale is stretched over, so a
  /// uniform scene does not turn into colourful sensor noise.
  double minSpan = 10.0;

  /// User measurement points in sensor coordinates.
  final List<MeasurePoint> measurePoints = <MeasurePoint>[];
  int _nextPointId = 1;
  static const int maxMeasurePoints = 8;

  final appThemeTick = ValueNotifier<(AppLanguage, bool, AppThemeColor)>((
    AppLanguage.system,
    false,
    AppThemeColor.iceBlue,
  ));
  final overlayTick = ValueNotifier<int>(0);

  void _overlayChanged() {
    if (!_disposed) overlayTick.value++;
  }

  /// Incremented whenever a new [image] is ready; capture and streaming
  /// listen to this instead of to every state change.
  final ValueNotifier<int> frameTick = ValueNotifier<int>(0);

  /// Colour scale of the latest frame, in °C.
  double scaleLow = 0;
  double scaleHigh = 1;

  double _zoomFactor = 1;
  double get zoomFactor => _zoomFactor;

  bool marginScale = true;
  bool immersivePure = false;

  Future<void> setMarginScale(bool enabled) async {
    marginScale = enabled;
    notifyListeners();
    await (await SharedPreferences.getInstance()).setBool(
      'marginScale',
      enabled,
    );
  }

  Future<void> setImmersivePure(bool enabled) async {
    immersivePure = enabled;
    notifyListeners();
    await (await SharedPreferences.getInstance()).setBool(
      'immersivePure',
      enabled,
    );
  }

  bool focusAssistEnabled = true;
  bool dualCenterGuide = true;
  ui.Offset dualGuidePos = const ui.Offset(.5, .5);
  bool get dualGuideIsCentered =>
      (dualGuidePos.dx - .5).abs() < 1e-4 &&
      (dualGuidePos.dy - .5).abs() < 1e-4;

  static double _guideAxis(Object? value) =>
      value is num && value.isFinite ? value.clamp(.05, .95).toDouble() : .5;

  Future<void> setDualGuidePos(ui.Offset value, {bool persist = true}) async {
    final pos = ui.Offset(_guideAxis(value.dx), _guideAxis(value.dy));
    if (!persist && dualGuidePos == pos) return;
    dualGuidePos = pos;
    if (!persist) {
      _overlayChanged();
      return;
    }
    notifyListeners();
    final prefs = await SharedPreferences.getInstance();
    await Future.wait([
      prefs.setDouble('dualGuideX', pos.dx),
      prefs.setDouble('dualGuideY', pos.dy),
    ]);
  }

  Future<void> resetDualGuidePos() => setDualGuidePos(const ui.Offset(.5, .5));

  final FocusAssistMeter _focusMeter = FocusAssistMeter();
  double get focusScore => _focusMeter.score;
  double get focusPeak => _focusMeter.peakScore;
  double get focusRatio => _focusMeter.ratio;

  bool volumeKeysEnabled = true;
  bool nightUi = false;
  AppThemeColor themeColor = AppThemeColor.iceBlue;

  Future<void> setThemeColor(AppThemeColor value) async {
    themeColor = value;
    if (!_disposed) appThemeTick.value = (appLanguage, nightUi, themeColor);
    notifyListeners();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('themeColor', value.name);
  }

  void setZoomFactor(double value) {
    final double zoom = value.clamp(1.0, 4.0);
    if (_zoomFactor == zoom) return;
    _zoomFactor = zoom;
    _focusMeter.reset();
    _overlayChanged();
  }

  void cycleZoom() =>
      setZoomFactor(zoomFactor >= 3.8 ? 1 : (zoomFactor < 2 ? 2 : 4));

  Future<void> setDualCenterGuide(bool enabled) async {
    if (dualCenterGuide == enabled) return;
    dualCenterGuide = enabled;
    notifyListeners();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool('dualCenterGuide', enabled);
  }

  Future<void> setFocusAssistEnabled(bool enabled) async {
    if (focusAssistEnabled == enabled) return;
    focusAssistEnabled = enabled;
    _focusMeter.reset();
    final saved = SharedPreferences.getInstance().then(
      (prefs) => prefs.setBool('focusAssistEnabled', enabled),
    );
    notifyListeners();
    await saved;
  }

  void resetFocusPeak() {
    _focusMeter.reset();
    notifyListeners();
  }

  Future<void> handleVolumeKey(String key) async {
    if (!volumeKeysEnabled) return;
    if (key == 'volume_up') {
      cycleZoom();
    } else if (key == 'volume_down' &&
        streaming &&
        !busy &&
        canTriggerShutter) {
      HapticFeedback.selectionClick();
      await runShutterCorrection();
    }
  }

  Future<void> lockCurrentScale() async {
    if (fixedScale || coldPreview) return;
    fixedMin = scaleLow.isFinite ? scaleLow : fixedMin;
    fixedMax = scaleHigh.isFinite
        ? math.max(scaleHigh, fixedMin + 1)
        : fixedMin + 1;
    fixedScale = true;
    notifyListeners();
    final prefs = await SharedPreferences.getInstance();
    await Future.wait([
      prefs.setDouble('fixedMin', fixedMin),
      prefs.setDouble('fixedMax', fixedMax),
      prefs.setBool('fixedScale', fixedScale),
    ]);
  }

  Future<void> toggleScaleLock() =>
      fixedScale ? applySetting('fixedScale', false) : lockCurrentScale();

  /// Fixed colour scale instead of following the scene.
  bool fixedScale = false;
  double fixedMin = 15;
  double fixedMax = 40;

  /// Which overlay elements are shown and where clock and scale sit.
  SceneLayout layout = const SceneLayout();

  /// Clockwise quarter turns of the whole display (image, scale, clock and
  /// markers together) on the phone screen, for portrait or landscape use.
  /// Photos, videos and the stream keep the reading orientation.

  /// Outline around marker labels: 0 shadow only, 1 normal, 2 thick.
  int labelOutline = 1;

  /// Lens shading correction measured on a uniform surface (per camera).
  FlatField? flatField;
  bool flatFieldEnabled = true;

  /// Shutter-corrected counts before the lens shading correction, used to
  /// measure the shading.
  Uint16List? _preFlatCounts;
  bool _collectingFlatField = false;
  Uint16List _processedScratch = Uint16List(0);
  final _histogram = Uint32List(kTableSize);
  final _colorLut = Uint32List(kTableSize);
  final _scalarLut = Uint32List(kTableSize);
  Uint32List _rgbaScratch = Uint32List(0);
  Uint32List _scalarScratch = Uint32List(0);

  TemperatureTableKey? _tableCacheKey;
  TemperatureTable? _cachedTable;
  @visibleForTesting
  int tableBuildCount = 0;

  /// Flip the thermal image horizontally (after rotation).
  bool mirror = false;

  /// GPU scalar-domain upscaling, temperature-domain DDE & RCAS sharpening.
  EnhanceMode enhanceMode = kDefaultEnhanceMode;
  EnhanceMode _lastActiveEnhanceMode = kDefaultEnhanceMode;
  double enhanceStrength = kDefaultEnhanceStrength;
  double ddeStrength = kDefaultDdeStrength;

  /// Backwards-compatible boolean getter.
  bool get enhanceEnabled => enhanceMode != EnhanceMode.off;

  /// Plateau Histogram Equalization to compress cold-sky dynamic range.
  bool plateauHe = kDefaultPlateauHeEnabled;

  /// Asset path of the compiled thermal upscaling fragment shader.
  static const String enhanceShaderAsset = 'shaders/thermal_upscale.frag';

  ui.FragmentProgram? enhanceProgram;
  ui.Image? scalarImage;
  ui.Image? paletteLutImage;
  final PlateauEqualizer _plateau = PlateauEqualizer();
  final _coldGuard = T2ColdGuard();
  T2ColdRecoverer? _coldRecovery;
  double? _coldLoOff, _coldHiOff;

  void _interruptColdPreview() {
    _coldGuard.resetTemporal();
    _coldRecovery?.resetTemporal();
    _heldColdFrame = false;
  }

  bool get coldShutterFailed => _coldGuard.shutterFailed;
  bool get coldPreview => _coldGuard.active;
  int _coldHeld = 0;
  final _meter = DisplayMeter();
  Float32List _noise = Float32List(0);
  Duration? _exposureTime, _exposureResume;
  void _resetExposure() {
    _exposureTime = null;
    _coldLoOff = _coldHiOff = null;
    _plateau.reset();
    _meter.reset();
    _lastToneCurve = null;
  }

  final GuidedDdeFilter _ddeFilter = GuidedDdeFilter();
  Float32List _tempScratch = Float32List(0);
  Float32List _normScratch = Float32List(0);
  Float32List? _lastToneCurve;
  @visibleForTesting
  List<double>? get displayCurve => _lastToneCurve?.toList();
  @visibleForTesting
  bool get hasDisplayCurve => _lastToneCurve != null;
  bool _enhancerInitStarted = false;

  /// Hottest/coldest marker positions in sensor pixels, smoothed so they
  /// glide instead of jumping across evenly warm areas.
  (double, double)? hotMarker;
  (double, double)? coldMarker;
  (int, int)? _hotTarget;
  (int, int)? _coldTarget;

  /// A new hottest/coldest pixel takes over only if it beats the current
  /// one by this much.
  static const double markerHysteresis = 0.2;

  /// Fraction of the remaining distance a marker moves per frame.
  static const double markerSmoothing = 0.35;
  ShutterCorrection? correction;
  T2sFrame? frame;
  Uint16List? processedCounts;
  TemperatureTable? table;
  FrameStats? stats;
  ui.Image? image;
  (int, int)? point;
  double fps = 0;
  int framesReceived = 0;
  // Gaps in the native latest-frame queue, distinct from busy render skips.
  int sequenceGaps = 0;
  int skippedLiveRenders = 0;
  Future<bool> ensureCameraPermission() => _camera.ensureCameraPermission();
  int undecodableFrames = 0;
  String lastFrameInfo = '';

  final ProbeLogBuffer _logBuffer = ProbeLogBuffer();
  final StreamErrorClassifier _streamErrorClassifier = StreamErrorClassifier();

  List<String> get logLines => _logBuffer.lines;

  /// Resolved device serial number, falling back to frame metadata on Android
  /// 10+ where USB descriptor serials are often empty.
  ResolvedSerial get resolvedSerial => resolveDeviceSerial(
    usbSerial: device?.serialNumber,
    metadataSerial: frame?.meta?.serialNumber,
  );

  Timer? _pollTimer;
  int _ticksAtLastStats = 0;
  int _lastStatsFrame = 0;
  int _lastSequence = -1;
  final Stopwatch _fpsWatch = Stopwatch();
  int _fpsFrames = 0;
  int _renderGeneration = 0;
  Duration? _renderStarted;
  bool get _rendering => _renderStarted != null;
  ui.Image? _pendingRgba, _pendingScalar;

  void _invalidateRender() {
    _renderGeneration++;
    if (_rendering) {
      // An abandoned decoder may still be reading either scratch buffer.
      _rgbaScratch = Uint32List(0);
      _scalarScratch = Uint32List(0);
    }
    _renderStarted = null;
    _pendingRgba?.dispose();
    _pendingScalar?.dispose();
    _pendingRgba = _pendingScalar = null;
    _renderDirty = false;
  }

  bool _renderDirty = false;
  // Zero releases the shutter. Never reuse a token while a previous
  // keepalive may still be asleep on this same connection.
  int _nextShutterHoldToken = 0;
  int _shutterHoldToken = 0;
  bool get _holdShutter => _shutterHoldToken != 0;

  /// A shutter correction has been attempted since connecting.
  bool _correctionAttempted = false;

  /// Stream layout of the connected camera.
  CameraFamily family = CameraFamily.xtherm;

  /// Catalogue entry of the connected camera, null if unknown.
  KnownCamera? knownModel;

  /// Display name of the connected camera.
  String cameraName = '';

  /// Xtherm camera of unknown revision: decided from the first frames.
  bool _revisionPending = false;

  /// Manual Diagnostics overrides for the current connection; once set,
  /// automatic revision detection and metadata fallback will not overwrite them.
  bool _manualRevision = false;
  bool _manualShutterSource = false;

  /// Ensures the metadata physical-plausibility fallback runs at most once per
  /// connection so it never oscillates.
  bool _metadataFallbackTriggered = false;

  Tiny1cCommands get _tiny1c => Tiny1cCommands(_camera.controlTransfer);

  /// Whether the app can trigger the camera's shutter (Tiny1-C modules
  /// calibrate on their own and offer no known command for it).
  bool get canTriggerShutter => family == CameraFamily.xtherm;

  /// True while a V2 camera streams but has no shutter reference yet: the
  /// image would still show the raw stripes, so it is not shown.
  bool get calibrationPending =>
      streaming &&
      family == CameraFamily.xtherm &&
      (_revisionPending ||
          (settings.revision == HardwareRevision.v2 &&
              correction == null &&
              !_correctionAttempted));

  /// Repeat the shutter correction on its own as the camera drifts.
  bool autoShutter = true;

  /// Anchor corrected frames at the model's shutter level (true) or at the
  /// reference mean (false, the IR-Py-Thermal behaviour).
  bool anchorToModel = true;
  double _correctionFpa = double.nan;
  final Stopwatch _correctionAge = Stopwatch();
  final Stopwatch _connectedFor = Stopwatch();

  /// The shutter takes a moment to open again; frames in that window still
  /// show the shutter and are not displayed.
  Duration? _v1ReadyAt;
  final Stopwatch _shutterReleased = Stopwatch();

  /// Sensor temperature change that triggers a new shutter correction.
  static const double reNucFpaDelta = 0.3;

  /// Minimum time between two automatic shutter corrections.
  static const Duration minReNucInterval = Duration(seconds: 20);

  void log(String message) {
    if (_disposed) return;
    _logBuffer.add(message);
    debugPrint('[probe] $message');
    notifyListeners();
  }

  // ---------------------------------------------------------------------
  // Devices
  // ---------------------------------------------------------------------

  Future<void> refreshDevices() async {
    try {
      final found = await _camera.listUsbDevices();
      if (_disposed) return;
      devices = found;
      for (final UvcUsbDevice d in devices) {
        log(
          'Found ${d.displayName} ${usbId(d.vendorId, d.productId)} '
          'manufacturer="${d.manufacturerName}" product="${d.productName}" '
          'serial="${d.serialNumber}"',
        );
      }
      if (devices.isEmpty) log('No UVC device found');
    } catch (e) {
      if (_disposed) return;
      devices = [];
      log('Listing devices failed: $e');
    }
    notifyListeners();
  }

  /// Isolate malformed persisted fields so other preferences still load.
  T? _read<T>(String key, T? Function() read) {
    try {
      final value = read();
      if (value is double && !value.isFinite) {
        throw const FormatException('nonfinite');
      }
      return value;
    } catch (e) {
      log('Invalid stored $key (${e.runtimeType}); using default');
      return null;
    }
  }

  Future<void> loadPreferences() async {
    final SharedPreferences prefs = await SharedPreferences.getInstance();
    orientationMode = ScreenOrientationMode.parse(prefs.get('orientationMode'));
    dualGuidePos = ui.Offset(
      _guideAxis(prefs.get('dualGuideX')),
      _guideAxis(prefs.get('dualGuideY')),
    );
    dualCenterGuide =
        _read('dualCenterGuide', () => prefs.getBool('dualCenterGuide')) ??
        true;
    marginScale =
        _read('marginScale', () => prefs.getBool('marginScale')) ?? true;
    immersivePure =
        _read('immersivePure', () => prefs.getBool('immersivePure')) ?? false;
    focusAssistEnabled =
        _read(
          'focusAssistEnabled',
          () => prefs.getBool('focusAssistEnabled'),
        ) ??
        true;
    appLanguage = AppLanguage.parse(prefs.get('appLanguage'));
    primaryToolbarAction = QuickAction.parsePrimary(
      prefs.get('primaryToolbarAction'),
    );
    final Object? savedQuickActions = prefs.get('quickActions');
    quickActions = QuickAction.decode(
      savedQuickActions is List
          ? savedQuickActions.whereType<String>().toList()
          : null,
    );
    quarterTurns =
        _read('quarterTurns', () => prefs.getInt('quarterTurns')) ?? 1;
    minSpan = _read('minSpan', () => prefs.getDouble('minSpan')) ?? 10.0;
    autoShutter =
        _read('autoShutter', () => prefs.getBool('autoShutter')) ?? true;
    volumeKeysEnabled =
        _read('volumeKeysEnabled', () => prefs.getBool('volumeKeysEnabled')) ??
        true;
    themeColor = AppThemeColor.values.firstWhere(
      (color) => color.name == prefs.get('themeColor'),
      orElse: () => AppThemeColor.iceBlue,
    );
    nightUi = _read('nightUi', () => prefs.getBool('nightUi')) ?? false;
    if (!_disposed) appThemeTick.value = (appLanguage, nightUi, themeColor);
    fixedScale =
        _read('fixedScale', () => prefs.getBool('fixedScale')) ?? false;
    fixedMin = _read('fixedMin', () => prefs.getDouble('fixedMin')) ?? 15;
    fixedMax = _read('fixedMax', () => prefs.getDouble('fixedMax')) ?? 40;
    final String? layoutJson = _read('layout', () => prefs.getString('layout'));
    final int? oldCorner = _read(
      'timestampCorner',
      () => prefs.getInt('timestampCorner'),
    );
    layout = layoutJson != null
        ? _read(
                'layout',
                () => SceneLayout.fromJson(
                  jsonDecode(layoutJson) as Map<String, dynamic>,
                ),
              ) ??
              const SceneLayout()
        : (oldCorner != null
              ? SceneLayout.fromTimestampCorner(oldCorner)
              : const SceneLayout());
    labelOutline =
        _read('labelOutline', () => prefs.getInt('labelOutline')) ?? 1;
    mirror = _read('mirror', () => prefs.getBool('mirror')) ?? false;
    flatFieldEnabled =
        _read('flatFieldEnabled', () => prefs.getBool('flatFieldEnabled')) ??
        true;
    final enhance =
        _read('enhancement', () => ThermalEnhanceConfig.fromPrefs(prefs)) ??
        const ThermalEnhanceConfig();
    enhanceMode = enhance.enhanceMode;
    if (enhanceMode != EnhanceMode.off) {
      _lastActiveEnhanceMode = enhanceMode;
    }
    enhanceStrength = enhance.enhanceStrength;
    ddeStrength = enhance.ddeStrength;
    plateauHe = enhance.plateauHe;
    final String? paletteName = _read(
      'palette',
      () => prefs.getString('palette'),
    );
    _palette = Palette.all.firstWhere(
      (Palette p) => p.name == paletteName,
      orElse: () => Palette.iron,
    );
    _highlightSpan = _normalizeHighlightSpan(
      _read('highlightSpan', () => prefs.getDouble('highlightSpan')) ?? 0.0,
    );
    if (highlightSpan > 0) _lastHighlightSpan = highlightSpan;
    final Future<void> lutReady = _syncActivePaletteLut();
    unawaited(_initEnhancer(lutReady));
    notifyListeners();
  }

  Future<void> _initEnhancer(Future<void> lutReady) async {
    if (_enhancerInitStarted) return;
    _enhancerInitStarted = true;
    try {
      final ui.FragmentProgram program = await ui.FragmentProgram.fromAsset(
        enhanceShaderAsset,
      );
      await lutReady;
      if (_disposed) return;
      enhanceProgram = program;
      log('Loaded GPU enhance shader');
      _reRenderCurrent();
      notifyListeners();
    } catch (e) {
      debugPrint('[probe] GPU enhance shader unavailable, using fallback: $e');
    }
  }

  /// Display settings shared with the web remote.
  Map<String, Object> viewSettings() => <String, Object>{
    'palette': palette.name,
    'highlightSpan': highlightSpan,
    'quarterTurns': quarterTurns,
    'minSpan': minSpan,
    'dualCenterGuide': dualCenterGuide,
    'dualGuideX': dualGuidePos.dx,
    'dualGuideY': dualGuidePos.dy,
    'focusAssistEnabled': focusAssistEnabled,
    'fixedScale': fixedScale,
    'fixedMin': fixedMin,
    'fixedMax': fixedMax,
    'layout': layout.toJson(),
    'labelOutline': labelOutline,
    'autoShutter': autoShutter,
    'mirror': mirror,
    'flatField': flatFieldEnabled,
    'flatFieldCalibrated': flatField != null,
  };

  /// Applies one display setting by name (from the settings page or the
  /// web remote) and persists it. Unknown keys are ignored.
  Future<void> applySetting(String key, Object? value) async {
    final SharedPreferences prefs = await SharedPreferences.getInstance();
    double? asDouble() => value is num ? value.toDouble() : null;
    int? asInt() => value is num ? value.round() : null;
    switch (key) {
      case 'palette':
        final Palette? p = Palette.all
            .where((Palette p) => p.name == value)
            .firstOrNull;
        if (p != null) await setPalette(p);
        return;
      case 'highlightSpan':
        final double? v = asDouble();
        if (v != null) await setHighlightSpan(v);
        return;
      case 'quarterTurns':
        final int? v = asInt();
        if (v == null) return;
        quarterTurns = v % 4;
        await prefs.setInt('quarterTurns', quarterTurns);
      case 'minSpan':
        final double? v = asDouble();
        if (v == null) return;
        minSpan = v.clamp(0, 50).toDouble();
        await prefs.setDouble('minSpan', minSpan);
      case 'volumeKeysEnabled':
        if (value is! bool) return;
        volumeKeysEnabled = value;
        await prefs.setBool(key, value);
      case 'dualCenterGuide':
        if (value is bool) await setDualCenterGuide(value);
        return;
      case 'focusAssistEnabled':
        if (value is bool) await setFocusAssistEnabled(value);
        return;
      case 'nightUi':
        if (value is! bool) return;
        nightUi = value;
        if (!_disposed) appThemeTick.value = (appLanguage, nightUi, themeColor);
        await prefs.setBool(key, value);
      case 'fixedScale':
        if (value is! bool) return;
        fixedScale = value;
        await prefs.setBool('fixedScale', value);
      case 'fixedMin':
        final double? v = asDouble();
        if (v == null) return;
        fixedMin = v;
        await prefs.setDouble('fixedMin', v);
      case 'fixedMax':
        final double? v = asDouble();
        if (v == null) return;
        fixedMax = v;
        await prefs.setDouble('fixedMax', v);
      case 'layout':
        if (value is! Map) return;
        await setLayout(
          SceneLayout.fromJson(Map<String, dynamic>.from(value), layout),
        );
        return;
      case 'labelOutline':
        final int? v = asInt();
        if (v == null) return;
        labelOutline = v.clamp(0, 2);
        await prefs.setInt('labelOutline', labelOutline);
      case 'autoShutter':
        if (value is bool) await setAutoShutter(value);
        return;
      case 'flatField':
        if (value is! bool) return;
        flatFieldEnabled = value;
        await prefs.setBool('flatFieldEnabled', value);
      case 'viewTurns':
        return;
      case 'mirror':
        if (value is! bool) return;
        mirror = value;
        await prefs.setBool('mirror', value);
      case 'enhanceMode':
        if (value is String) {
          final EnhanceMode? parsed = ThermalEnhanceConfig.parseMode(value);
          if (parsed != null) await setEnhanceMode(parsed);
        }
        return;
      case 'enhanceEnabled':
        if (value is bool) await setEnhanceEnabled(value);
        return;
      case 'enhanceStrength':
        final double? v = asDouble();
        if (v != null) await setEnhanceStrength(v);
        return;
      case 'ddeStrength':
        final double? v = asDouble();
        if (v != null) await setDdeStrength(v);
        return;
      case 'plateauHe':
        if (value is bool) await setPlateauHe(value);
        return;
      default:
        return;
    }
    notifyListeners();
  }

  /// Changes the overlay layout; [persist] false while dragging.
  Future<void> setLayout(
    SceneLayout value, {
    bool persist = true,
    bool dragOnly = false,
  }) async {
    layout = value;
    if (dragOnly) {
      _overlayChanged();
    } else {
      notifyListeners();
    }
    if (!persist) return;
    final SharedPreferences prefs = await SharedPreferences.getInstance();
    await prefs.setString('layout', jsonEncode(value.toJson()));
  }

  Future<void> setMinSpan(double value) async {
    minSpan = value;
    notifyListeners();
    final SharedPreferences prefs = await SharedPreferences.getInstance();
    await prefs.setDouble('minSpan', value);
  }

  Future<void> setEnhanceMode(EnhanceMode mode) async {
    final autoEnable = mode == EnhanceMode.bird && enhanceMode != mode;
    if (enhanceMode != mode) _resetExposure();
    if (autoEnable) plateauHe = true;
    enhanceMode = mode;
    if (mode != EnhanceMode.off) {
      _lastActiveEnhanceMode = mode;
    }
    _reRenderCurrent();
    notifyListeners();
    final SharedPreferences prefs = await SharedPreferences.getInstance();
    if (autoEnable) {
      await prefs.setBool(ThermalEnhanceConfig.keyPlateauHe, plateauHe);
    }
    await prefs.setString(ThermalEnhanceConfig.keyEnhanceMode, mode.name);
    await prefs.setBool(ThermalEnhanceConfig.keyEnhanceEnabled, enhanceEnabled);
  }

  Future<void> setEnhanceEnabled(bool value) async {
    await setEnhanceMode(value ? _lastActiveEnhanceMode : EnhanceMode.off);
  }

  Future<void> setEnhanceStrength(double value, {bool persist = true}) async {
    enhanceStrength = value.clamp(0.0, 1.0);
    notifyListeners();
    if (!persist) return;
    final SharedPreferences prefs = await SharedPreferences.getInstance();
    await prefs.setDouble(
      ThermalEnhanceConfig.keyEnhanceStrength,
      enhanceStrength,
    );
  }

  Future<void> setDdeStrength(double value, {bool persist = true}) async {
    ddeStrength = value.clamp(0.0, 1.0);
    _reRenderCurrent();
    notifyListeners();
    if (!persist) return;
    final SharedPreferences prefs = await SharedPreferences.getInstance();
    await prefs.setDouble(ThermalEnhanceConfig.keyDdeStrength, ddeStrength);
  }

  Future<void> setPlateauHe(bool value) async {
    plateauHe = value;
    _resetExposure();
    _reRenderCurrent();
    notifyListeners();
    final SharedPreferences prefs = await SharedPreferences.getInstance();
    await prefs.setBool(ThermalEnhanceConfig.keyPlateauHe, value);
  }

  void _reRenderCurrent() {
    if (_rendering) {
      _renderDirty = true;
      return;
    }
    final T2sFrame? f = frame;
    final Uint16List? counts = processedCounts;
    final TemperatureTable? t = table;
    final FrameStats? s = stats;
    if (f == null || counts == null || t == null || s == null) return;
    final bool showTemp =
        !coldPreview && displaySource == DisplaySource.temperature;
    final Uint16List shown =
        !coldPreview && displaySource == DisplaySource.rawCounts
        ? f.counts
        : counts;
    if (_holdShutter ||
        _v1ReadyAt != null ||
        (_shutterReleased.isRunning &&
            _shutterReleased.elapsed < const Duration(milliseconds: 800))) {
      return;
    }
    if (_exposureTime == null &&
        !coldPreview &&
        !_meterDisplay(f, shown, t, showTemp)) {
      return;
    }
    _render(
      shown,
      f.width,
      f.height,
      t,
      showTemp,
      scaleLow,
      scaleHigh,
      toneCurve: plateauHe && !coldPreview ? _lastToneCurve : null,
    );
  }

  // ---------------------------------------------------------------------
  // Measurement points
  // ---------------------------------------------------------------------

  MeasurePoint? addMeasurePoint(int x, int y) {
    if (measurePoints.length >= maxMeasurePoints) return null;
    final MeasurePoint p = MeasurePoint(_nextPointId++, x, y);
    measurePoints.add(p);
    notifyListeners();
    return p;
  }

  void moveMeasurePoint(MeasurePoint p, int x, int y) {
    p
      ..x = x
      ..y = y;
    _overlayChanged();
  }

  void removeMeasurePoint(MeasurePoint p) {
    measurePoints.remove(p);
    notifyListeners();
  }

  /// Temperature of the 3x3 neighbourhood around a sensor pixel.
  double? temperatureAt(int x, int y) {
    if (coldPreview) return null;
    final T2sFrame? f = frame;
    final Uint16List? counts = processedCounts;
    final TemperatureTable? t = table;
    if (f == null || counts == null || t == null) return null;
    return t.lookup(_spotCount(counts, f.width, f.height, (x, y)));
  }

  /// Per-pixel temperatures of the latest frame in 1/50 °C (sensor
  /// orientation), -32768 where the model has no value. Used by the web
  /// viewer, which colours the image itself.
  Int16List? temperatureGrid() {
    if (coldPreview) return null;
    final Uint16List? counts = processedCounts;
    final TemperatureTable? t = table;
    if (counts == null || t == null) return null;
    final Int16List lut = Int16List(kTableSize);
    for (int c = 0; c < kTableSize; c++) {
      final double v = t.values[c];
      lut[c] = v.isNaN ? -32768 : (v * 50).round().clamp(-32767, 32767);
    }
    final Int16List out = Int16List(counts.length);
    for (int i = 0; i < counts.length; i++) {
      out[i] = lut[counts[i].clamp(0, kTableSize - 1)];
    }
    return out;
  }

  Timer? _usbRetry;
  bool _usbForeground = true;
  bool _scanning = false;

  void setUsbForeground(bool foreground) {
    _usbForeground = foreground;
    _usbRetry?.cancel();
    if (foreground &&
        !_disposed &&
        !busy &&
        !streaming &&
        !_scanning &&
        !_manuallyDisconnected &&
        !_releasedForBackground) {
      _usbRetry = Timer(const Duration(milliseconds: 350), autoConnect);
    }
  }

  Future<void> autoConnect() => _scanAndConnect(2);

  Future<void> _scanAndConnect(int retries, {bool allowReset = true}) async {
    if (_disposed ||
        !_usbForeground ||
        _background ||
        streaming ||
        busy ||
        _scanning) {
      return;
    }
    _manuallyDisconnected = false;
    _usbRetry?.cancel();
    final gen = _connectGen;
    _scanning = true;
    try {
      await refreshDevices();
    } finally {
      _scanning = false;
    }
    if (!_isCurrent(gen) ||
        !_usbForeground ||
        _background ||
        streaming ||
        busy) {
      return;
    }
    final List<UvcUsbDevice> known = devices
        .where(
          (UvcUsbDevice d) =>
              knownCamera(
                usbId(d.vendorId, d.productId),
                product: d.productName,
                serial: d.serialNumber,
              ) !=
              null,
        )
        .toList();
    final List<UvcUsbDevice> pick = known.isNotEmpty ? known : devices;
    if (pick.length == 1) {
      log('Auto-connecting to ${pick.first.displayName}');
      await _connect(pick.first, allowReset: allowReset);
      // Only retry empty scans. connect owns the single hardware retry.
      return;
    } else if (pick.isNotEmpty) {
      return;
    }
    if (retries > 0 && _usbForeground && !busy && !streaming) {
      _usbRetry = Timer(
        Duration(milliseconds: retries == 2 ? 500 : 1000),
        () => _scanAndConnect(retries - 1, allowReset: allowReset),
      );
    }
  }

  static bool _sameModel(UvcUsbDevice a, UvcUsbDevice b) =>
      a.vendorId == b.vendorId && a.productId == b.productId;

  static bool _canReset(UvcErrorCode? code, String? message) {
    if (code == UvcErrorCode.access ||
        code == UvcErrorCode.interrupted ||
        code == UvcErrorCode.busy ||
        code == UvcErrorCode.invalidMode ||
        code == UvcErrorCode.notSupported) {
      return false;
    }
    return !RegExp(
      r'permission|access denied|EACCES|EPERM',
      caseSensitive: false,
    ).hasMatch(message ?? '');
  }

  Future<UvcUsbDevice?> _resetAndFind(UvcUsbDevice target, int gen) async {
    try {
      final before = await _camera.listUsbDevices();
      if (!_isCurrent(gen)) return null;
      if (!before.any(
        (d) =>
            d.deviceId == target.deviceId &&
            _sameModel(d, target) &&
            d.hasPermission,
      )) {
        log('USB reset skipped: original device absent or not authorized');
        return null;
      }
      _lastReset = target;
      final ok = await _camera.resetUsbDevice(target.deviceId);
      if (!_isCurrent(gen)) return null;
      log(
        'USB reset ${target.deviceId}: ${ok ? "succeeded" : "failed or unavailable"}',
      );
      await Future<void>.delayed(usbResetDelay);
      if (!_isCurrent(gen)) return null;
      final after = await _camera.listUsbDevices();
      if (!_isCurrent(gen)) return null;
      devices = after;
      final matches = after.where((d) => _sameModel(d, target)).toList();
      for (final d in matches) {
        if (d.deviceId == target.deviceId) return d;
      }
      // Never guess between multiple cameras of the same model.
      if (matches.length == 1) return matches.single;
      log('USB retry stopped: no unique device after reset');
    } catch (error) {
      if (_isCurrent(gen)) log('USB reset failed: $error');
    }
    return null;
  }

  Future<_UsbStart> _openPreview(UvcUsbDevice target, int gen) async {
    Completer<void>? starting;
    UvcCamera? opening;
    var hardwareOperation = false;
    try {
      device = target;
      final String id = usbId(target.vendorId, target.productId);
      final KnownCamera? known = knownCamera(
        id,
        product: target.productName,
        serial: target.serialNumber,
      );
      knownModel = known;
      log('Opening $id (${known?.name ?? 'model not in the catalogue'})');
      // Android requires CAMERA before it grants USB access to a UVC device.
      final bool cameraGranted = await _camera.ensureCameraPermission();
      if (!_isCurrent(gen)) return _UsbStart.failed;
      log('Camera permission ${cameraGranted ? 'granted' : 'DENIED'}');
      if (!cameraGranted) {
        status = 'Camera permission denied';
        return _UsbStart.failed;
      }
      if (_pendingStart != null) {
        await _pendingStart;
        if (!_isCurrent(gen)) return _UsbStart.failed;
      }
      opening = _camera;
      starting = Completer<void>();
      _pendingStart = starting.future;
      hardwareOperation = true;
      await opening.openUsbDevice(target.deviceId);
      hardwareOperation = false;
      if (!_isCurrent(gen)) return _UsbStart.failed;
      log('USB device opened');

      modes = _camera.supportedModes();
      for (final UvcCameraMode m in modes) {
        log('Mode: ${m.label} (format ${m.frameFormat})');
      }
      final StreamChoice? choice = chooseStream(<OfferedMode>[
        for (int i = 0; i < modes.length; i++)
          OfferedMode(modes[i].formatName, modes[i].width, modes[i].height, i),
      ], known);
      if (choice == null) {
        status = 'Camera not supported';
        log('No supported stream layout among the offered modes');
        return _UsbStart.failed;
      }
      mode = modes[choice.modeIndex];
      family = choice.family;
      log('Protocol ${family.name}: ${choice.reason}');
      final previous = settings;
      if (family == CameraFamily.tiny1c) {
        // The module corrects itself; nothing to wait for.
        settings = settings.copyWith(revision: HardwareRevision.v1);
        _revisionPending = false;
        _correctionAttempted = true;
        cameraName = known?.name ?? 'Tiny1-C thermal camera';
      } else {
        final HardwareRevision? rev = known?.revision;
        final ShutterSource? src =
            known?.shutterSource ??
            (rev != null ? defaultShutterSourceFor(rev) : null);
        _revisionPending = rev == null;
        if (rev != null || src != null) {
          settings = settings.copyWith(revision: rev, shutterSource: src);
          log(
            'Model auto-selected: revision=${settings.revision.name}, '
            'shutterSource=${settings.shutterSource.name}',
          );
        } else {
          // Unknown Xtherm unit: start from the default V2/FPA baseline until
          // _detectRevision() or metadata plausibility fallback decides.
          settings = settings.copyWith(
            revision: HardwareRevision.v2,
            shutterSource: ShutterSource.fpa,
          );
        }
        cameraName = known?.name ?? 'Xtherm thermal camera';
      }
      if (_manualRevision) {
        _revisionPending = false;
        settings = settings.copyWith(revision: previous.revision);
      }
      if (_manualShutterSource) {
        settings = settings.copyWith(shutterSource: previous.shutterSource);
      }
      log('Starting ${mode!.label}');
      _streamErrorClassifier.resetForConnect(
        requiresRawMode: family == CameraFamily.xtherm,
      );
      hardwareOperation = true;
      final UvcPreviewStartResult result = await opening.startPreview(
        mode!,
        policy: UvcPreviewPolicy.sequenceOnly,
        timeout: const Duration(seconds: 6),
      );
      if (!_isCurrent(gen)) return _UsbStart.failed;
      hardwareOperation = false;
      log(
        'Preview start: success=${result.success} '
        'frames=${result.validFrameCount} errors=${result.errorCount} '
        '${result.lastError ?? ''}',
      );
      if (!result.success) {
        _streamErrorClassifier.reset();
        status = 'Stream did not start';
        return _canReset(result.errorCode, result.lastError)
            ? _UsbStart.retryable
            : _UsbStart.failed;
      }
      _previewStarted = true;
      return _UsbStart.started;
    } catch (error) {
      if (!_isCurrent(gen)) return _UsbStart.failed;
      status = 'Connect failed';
      log('Connect failed: $error');
      if (!hardwareOperation ||
          (error is PlatformException && error.code != 'open_failed') ||
          !_canReset(error is UvcException ? error.code : null, '$error')) {
        return _UsbStart.failed;
      }
      return _UsbStart.retryable;
    } finally {
      if (starting != null) {
        if (!_previewStarted && identical(opening, _camera)) {
          await _teardownHardware();
        }
        starting.complete();
        if (identical(_pendingStart, starting.future)) _pendingStart = null;
      }
    }
  }

  Future<void> connect(UvcUsbDevice target) =>
      _connect(target, allowReset: true);

  Future<void> _connect(UvcUsbDevice target, {required bool allowReset}) async {
    if (_disposed || busy) return;
    _usbRetry?.cancel();
    _manuallyDisconnected = false;
    if (pollingPaused) {
      _bgReleaseTimer ??= Timer(backgroundReleaseDelay, _releaseIdleUsb);
    }
    final preserve =
        _releasedForBackground &&
        device?.deviceId == target.deviceId &&
        _sameModel(device!, target);
    _releasedForBackground = false;
    busy = true;
    final int gen = ++_connectGen;
    try {
      await _disconnectInternal(
        keepLog: true,
        finalStatus: 'Opening ${target.displayName}…',
        preserveSession: preserve,
      );
      if (_pendingReset != null) await _pendingReset;
      if (!_isCurrent(gen)) return;
      final session = _camera;
      var outcome = await _openPreview(target, gen);
      if (!_isCurrent(gen)) return;
      // A timed-out session can still own the original fd. Leave it isolated.
      if (allowReset &&
          outcome == _UsbStart.retryable &&
          identical(session, _camera)) {
        final recovery = _pendingReset = _resetAndFind(target, gen);
        final retry = await recovery.whenComplete(() => _pendingReset = null);
        if (!_isCurrent(gen) || retry == null) return;
        log('Retrying USB open once for ${retry.deviceId}');
        outcome = await _openPreview(retry, gen);
        if (!_isCurrent(gen)) return;
        if (outcome != _UsbStart.started) log('USB retry failed: $status');
      }
      if (outcome != _UsbStart.started) return;
      _lastReset = null;
      _exposureResume = null;
      if (!coldPreview) _connectedFor.reset();
      _connectedFor.start();
      _startPolling();
      await _loadCalibration();
      if (!_isCurrent(gen)) return;
      status = 'Streaming';
      notifyListeners();

      await Future<void>.delayed(_rawModeDelay);
      if (!_isCurrent(gen) || !streaming) return;
      if (family == CameraFamily.xtherm) {
        final sent = await sendCommand(T2sCommand.rawMode, 'raw mode');
        if (!_isCurrent(gen) || !streaming) return;
        if (sent) {
          _streamErrorClassifier.markRawModeSent();
        } else {
          _rawModeFailed = true;
          log(
            'Raw mode command failed; camera may not deliver radiometric frames',
          );
        }
      } else {
        await _setupTiny1c();
        if (!_isCurrent(gen)) return;
      }
    } catch (e) {
      if (!_isCurrent(gen)) {
        return;
      }
      status = 'Connect failed';
      log('Connect failed: $e');
    } finally {
      if (_isCurrent(gen)) {
        busy = false;
        notifyListeners();
      }
    }
    if (!_isCurrent(gen) || !streaming || family != CameraFamily.xtherm) return;
    // Let the raw stream settle, then decide the revision if needed: V2
    // frames are unusable without a shutter reference taken by the app,
    // V1 cameras correct themselves and only need a shutter click.
    await Future<void>.delayed(_settleDelay);
    if (!_isCurrent(gen) || !streaming) return;
    var deadline = (_streamStartedAt ?? _now()).add(_calibrationTimeout);
    while (_isCurrent(gen) && streaming) {
      if (pollingPaused) {
        await (_resumeCalibration ??= Completer<void>()).future;
        deadline = _now().add(_calibrationTimeout);
      } else if (frame == null && _now().isBefore(deadline)) {
        await Future<void>.delayed(_calibrationPollStep);
      } else {
        break;
      }
    }
    if (!_isCurrent(gen) || !streaming) return;
    if (frame == null) {
      _revisionPending = false;
      _correctionAttempted = true;
      calibrationError = _rawModeFailed
          ? 'Raw mode command failed'
          : (undecodableFrames > 0
                ? 'Camera frames could not be decoded'
                : 'No frames received from camera');
      status = calibrationError!;
      log('Calibration timed out: $calibrationError');
      return;
    }
    if (_revisionPending) {
      _detectRevision();
      if (!_isCurrent(gen) || !streaming) return;
      await _loadCalibration();
      if (!_isCurrent(gen) || !streaming) return;
    }
    if (settings.revision == HardwareRevision.v2) {
      await runShutterCorrection();
    } else {
      if (!coldPreview || autoShutter) await triggerShutter(startup: true);
      if (!_isCurrent(gen) || !streaming) return;
      _correctionAttempted = true;
      notifyListeners();
    }
  }

  /// Uncorrected V2 frames show strong pixel-to-pixel stripes, frames a V1
  /// camera has corrected itself do not.
  void _detectRevision() {
    final T2sFrame? f = frame;
    _revisionPending = false;
    if (_manualRevision) {
      log('Keeping manually selected revision ${settings.revision.name}');
      return;
    }
    if (f == null) {
      final ShutterSource nextSource = _manualShutterSource
          ? settings.shutterSource
          : ShutterSource.fpa;
      settings = settings.copyWith(
        revision: HardwareRevision.v2,
        shutterSource: nextSource,
      );
      log(
        'No frame to judge the revision; assuming V2 '
        '(shutterSource=${settings.shutterSource.name})',
      );
      return;
    }
    double sum = 0;
    int n = 0;
    for (int y = 0; y < f.height; y += 2) {
      final int row = y * f.width;
      for (int x = 1; x < f.width; x++) {
        sum += (f.counts[row + x] - f.counts[row + x - 1]).abs();
        n++;
      }
    }
    final double pixelNoise = sum / n;
    final HardwareRevision rev = pixelNoise > 40
        ? HardwareRevision.v2
        : HardwareRevision.v1;
    final ShutterSource nextSource = _manualShutterSource
        ? settings.shutterSource
        : defaultShutterSourceFor(rev);
    settings = settings.copyWith(revision: rev, shutterSource: nextSource);
    log(
      'Revision ${rev.name} detected (pixel-to-pixel noise '
      '${pixelNoise.toStringAsFixed(1)} counts, '
      'shutterSource=${settings.shutterSource.name})',
    );
  }

  Future<void> _setupTiny1c() async {
    try {
      await _tiny1c.setEmissivity(0.95);
      log('Tiny1-C: emissivity 0.95');
    } catch (e) {
      log('Tiny1-C setup command failed: $e');
    }
  }

  Future<void> reconnect() async {
    if (_disposed) return;
    final UvcUsbDevice? target = device;
    final closing = _disconnect(keepLog: true);
    final gen = _connectGen;
    await closing;
    if (!_isCurrent(gen)) return;
    if (target != null) {
      await connect(target);
    } else {
      await autoConnect();
    }
  }

  Future<void> retryCalibration() async {
    if (_disposed || busy) return;
    if (!streaming || frame == null) {
      await reconnect();
      return;
    }
    calibrationError = null;
    _correctionAttempted = false;
    notifyListeners();
    await runShutterCorrection();
  }

  Future<void> disconnect({
    bool keepLog = false,
    String finalStatus = 'Not connected',
  }) {
    _manuallyDisconnected = true;
    return _disconnect(keepLog: keepLog, finalStatus: finalStatus);
  }

  Future<void> _disconnect({
    required bool keepLog,
    String finalStatus = 'Not connected',
  }) async {
    if (_disposed) return;
    _usbRetry?.cancel();
    _releasedForBackground = false;
    _connectGen++;
    busy = false;
    await _disconnectInternal(keepLog: keepLog, finalStatus: finalStatus);
  }

  Future<void> _teardownHardware() => _pendingTeardown ??= _closeHardware()
      .whenComplete(() => _pendingTeardown = null);

  Future<void> _closeHardware() async {
    final old = _camera;
    final preview = _previewStarted;
    _previewStarted = false;
    // Never query isPreviewing synchronously here. A detach close can
    // already hold the native mutex while waiting for USB callbacks.
    const deadline = Duration(milliseconds: 2200);
    var stage = 'stop';
    try {
      if (preview) await old.stopPreview().timeout(deadline);
      stage = 'close';
      if (preview || old.openedDeviceId != null || _pendingStart != null) {
        await old.closeUsbDevice().timeout(deadline);
      }
      return;
    } catch (e) {
      // Dispose only queues destroy behind the drain. Its native listener
      // and buffers stay rooted until that queue actually completes.
      unawaited(_deviceEventsSub?.cancel());
      unawaited(_streamErrorSub?.cancel());
      _pendingStart = null;
      unawaited(
        Future<void>.sync(old.dispose).catchError((Object error) {
          log('USB orphan cleanup: $error');
        }),
      );
      if (_disposed) return;
      _ownsCamera = true;
      _camera = cameraFactory();
      _listenToCamera();
      if (!_releasedForBackground) {
        status = e is TimeoutException
            ? 'USB stop timed out. Reconnect camera'
            : 'USB close failed. Reconnect camera';
      }
      log('USB $stage isolated old session: $e');
    }
  }

  Future<void> _disconnectInternal({
    required bool keepLog,
    required String finalStatus,
    bool preserveSession = false,
  }) async {
    _pollTimer?.cancel();
    _pollTimer = null;
    _streamStartedAt = null;
    _resumeCalibration?.complete();
    _resumeCalibration = null;
    _skipGap = false;
    unawaited(rawCapture.stop());
    _shutterHoldToken = 0;
    _v1ReadyAt = null;
    _shutterReleased.stop();
    if (preserveSession) {
      _interruptColdPreview();
    } else {
      _coldGuard.reset();
      _coldRecovery = null;
      _coldHeld = 0;
      _manualRevision = false;
      _manualShutterSource = false;
    }
    _lastStatsFrame = 0;
    _ticksAtLastStats = frameTick.value;
    _renderDirty = false;
    streamStalled = false;
    calibrationError = null;
    _rawModeFailed = false;
    _delivered = _decoded = _published = null;
    lastPublishedAt = null;
    _source = _publishedSource = 0;
    _heldColdFrame = false;
    _sourceTime = null;
    _invalidateRender();
    _consecutiveStreamErrors = 0;
    fps = 0;
    _tableCacheKey = null;
    _cachedTable = null;
    _collectingFlatField = false;
    _preFlatCounts = null;
    frame = null;
    _correctionAttempted = false;
    _revisionPending = false;
    _metadataFallbackTriggered = false;
    knownModel = null;
    hotMarker = null;
    coldMarker = null;
    _hotTarget = null;
    _coldTarget = null;
    processedCounts = null;
    table = null;
    stats = null;
    image?.dispose();
    image = null;
    scalarImage?.dispose();
    scalarImage = null;
    _resetExposure();
    _streamErrorClassifier.reset();
    correction = null;
    framesReceived = 0;
    sequenceGaps = 0;
    skippedLiveRenders = 0;
    undecodableFrames = 0;
    _lastSequence = -1;
    status = finalStatus;
    if (!keepLog) _logBuffer.clear();
    notifyListeners();
    await _teardownHardware();
  }

  // ---------------------------------------------------------------------
  // Commands
  // ---------------------------------------------------------------------

  Future<bool> sendCommand(
    int value,
    String label, {
    bool quiet = false,
  }) async {
    final gen = _connectGen;
    try {
      final Stopwatch sw = Stopwatch()..start();
      await _camera.setControlAsync(UvcControlId.zoomAbs, value);
      if (!_isCurrent(gen)) return false;
      final int ms = sw.elapsedMilliseconds;
      if (!quiet) log('Sent $label (0x${value.toRadixString(16)}) in $ms ms');
      if (quiet && ms > 100) {
        debugPrint('[probe] slow control transfer $label: $ms ms');
      }
      return true;
    } catch (e) {
      if (!_isCurrent(gen)) return false;
      log('Command $label (0x${value.toRadixString(16)}) failed: $e');
      return false;
    }
  }

  Future<void> triggerShutter({bool startup = false}) async {
    final gen = _connectGen;
    final failed = coldShutterFailed;
    final sent = await _coldGuard.tryShutter(
      _elapsed,
      () => sendCommand(T2sCommand.shutter, 'shutter'),
      () => _isCurrent(gen) && streaming,
    );
    if (!_isCurrent(gen) || !streaming) return;
    if (sent) {
      _interruptColdPreview();
      _resetExposure();
      if (startup) {
        _v1ReadyAt = _elapsed + const Duration(milliseconds: 1200);
      } else if (!coldPreview) {
        _exposureResume =
            _connectedFor.elapsed + const Duration(milliseconds: 800);
      }
      if (coldPreview) {
        _shutterReleased
          ..reset()
          ..start();
      }
    }
    if (failed != coldShutterFailed) {
      _overlayChanged();
      notifyListeners();
    }
  }

  void setRange(MeasurementRange range) {
    if (family == CameraFamily.tiny1c) {
      // High gain = normal range, low gain = high temperature range.
      _tiny1c
          .setHighGain(range == MeasurementRange.normal)
          .then((_) => log('Tiny1-C: range ${range.name}'))
          .catchError((Object e) => log('Tiny1-C range command failed: $e'));
    } else {
      sendCommand(
        range == MeasurementRange.high
            ? T2sCommand.rangeHigh
            : T2sCommand.rangeNormal,
        'range ${range.name}',
      );
    }
    settings = settings.copyWith(range: range);
    notifyListeners();
  }

  /// Writes emissivity 0.95, 20 °C ambient/reflected, 1 m distance and
  /// commits them. Needed once on units that still report emissivity 0.02.
  Future<void> writeDefaultParameters() async {
    final gen = _connectGen;
    final List<(String, List<int>)> writes = <(String, List<int>)>[
      ('emissivity 0.95', encodeFloat(T2sParameter.emissivity, 0.95)),
      ('reflected 20 °C', encodeFloat(T2sParameter.reflectedTemp, 20)),
      ('air 20 °C', encodeFloat(T2sParameter.airTemp, 20)),
      ('distance 1 m', encodeUint16(T2sParameter.distance, 1)),
    ];
    for (final (String label, List<int> words) in writes) {
      bool ok = true;
      for (final int w in words) {
        if (!_isCurrent(gen)) return;
        ok &= await sendCommand(w, label, quiet: true);
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
      log('Parameter $label ${ok ? 'sent' : 'FAILED'}');
    }
    if (!_isCurrent(gen)) return;
    await sendCommand(T2sCommand.saveParameters, 'save parameters');
  }

  /// Closes the shutter, waits until the picture stops changing and
  /// averages several frames into a per-pixel reference (V2 only).
  ///
  /// Uncorrected V2 frames carry a strong sensor gradient and column
  /// stripes that stay when the shutter is closed, so "uniform" cannot be
  /// tested directly. Instead: the picture jumps when the shutter moves in,
  /// then holds still. The difference to the open picture is logged as
  /// evidence that the shutter really closed.
  Future<void> runShutterCorrection() async {
    if (_disposed || busy || !streaming || frame == null) return;
    final int gen = _connectGen;
    if (family == CameraFamily.tiny1c) {
      log('Tiny1-C cameras run their shutter calibration on their own');
      return;
    }
    if (settings.revision == HardwareRevision.v1) {
      await triggerShutter();
      return;
    }
    final int holdToken = ++_nextShutterHoldToken;
    _resetExposure();
    _shutterHoldToken = holdToken;
    busy = true;
    Timer? keepAlive;
    Future<bool>? inFlight;
    void scheduleKeepAlive() {
      keepAlive = Timer(_shutterKeepAliveDelay, () async {
        if (!_isCurrent(gen) || _shutterHoldToken != holdToken) return;
        inFlight = sendCommand(T2sCommand.shutter, 'shutter', quiet: true);
        await inFlight;
        inFlight = null;
        if (_isCurrent(gen) && _shutterHoldToken == holdToken) {
          scheduleKeepAlive();
        }
      });
    }

    status = 'Shutter correction…';
    notifyListeners();
    try {
      final T2sFrame open = frame!;
      await sendCommand(T2sCommand.shutter, 'shutter', quiet: true);
      if (!_isCurrent(gen) || _shutterHoldToken != holdToken) return;
      scheduleKeepAlive();

      final Stopwatch settle = Stopwatch()..start();
      Uint16List? previous;
      int stable = 0;
      double change = double.nan;
      while (_isCurrent(gen) &&
          streaming &&
          settle.elapsed < _shutterSettleTimeout) {
        await Future<void>.delayed(const Duration(milliseconds: 150));
        if (!_isCurrent(gen) || !streaming) return;
        final T2sFrame? f = frame;
        if (f == null || identical(f.counts, previous)) continue;
        if (previous != null) {
          change = blockStdDev(_diff(f.counts, previous), f.width, f.height);
        }
        final double vsOpen = blockStdDev(
          _diff(f.counts, open.counts),
          f.width,
          f.height,
        );
        debugPrint(
          '[probe]   t=${settle.elapsedMilliseconds} ms '
          'change=${change.toStringAsFixed(1)} '
          'vsOpen=${vsOpen.toStringAsFixed(1)} '
          'mean=${countsMean(f.counts).toStringAsFixed(1)}',
        );
        previous = f.counts;
        final bool still = change.isFinite && change < 4.0;
        stable = settle.elapsedMilliseconds > 600 && still ? stable + 1 : 0;
        if (stable >= 3) break;
      }
      final T2sFrame? closed = frame;
      if (!_isCurrent(gen) || !streaming || closed == null) return;
      final double vsOpen = blockStdDev(
        _diff(closed.counts, open.counts),
        closed.width,
        closed.height,
      );
      final double meanShift =
          countsMean(closed.counts) - countsMean(open.counts);
      log(
        'Shutter ${stable >= 3 ? 'settled' : 'NOT settled'} after '
        '${settle.elapsedMilliseconds} ms; closed vs open: structure '
        '${vsOpen.toStringAsFixed(1)}, mean shift '
        '${meanShift.toStringAsFixed(1)}',
      );

      final List<Uint16List> refs = <Uint16List>[];
      final Stopwatch collect = Stopwatch()..start();
      while (refs.length < 15 &&
          _isCurrent(gen) &&
          streaming &&
          collect.elapsed < _shutterCollectTimeout) {
        await Future<void>.delayed(const Duration(milliseconds: 30));
        if (!_isCurrent(gen) || !streaming) return;
        final T2sFrame? f = frame;
        if (f == null) continue;
        if (refs.isNotEmpty && identical(refs.last, f.counts)) continue;
        refs.add(f.counts);
      }
      if (refs.length < 5) {
        calibrationError = 'Shutter calibration failed';
        log(
          'Shutter correction failed: only ${refs.length} frames '
          'in ${collect.elapsedMilliseconds} ms',
        );
        return;
      }
      correction = ShutterCorrection.fromFrames(
        refs,
        closed.width,
        closed.height,
      );
      _correctionFpa = closed.meta!.fpaTemp(closed.profile!);
      _correctionAge
        ..reset()
        ..start();
      calibrationError = null;
      log(
        'Reference from ${refs.length} frames, mean '
        '${correction!.referenceMean.toStringAsFixed(1)}, '
        '${correction!.deadPixels.length} dead pixels',
      );
    } catch (e) {
      if (!_isCurrent(gen)) return;
      calibrationError = 'Shutter calibration failed';
      log('Shutter correction failed: $e');
    } finally {
      keepAlive?.cancel();
      if (_isCurrent(gen) && inFlight != null) {
        await inFlight;
        keepAlive?.cancel();
      }
      if (_isCurrent(gen)) {
        if (_shutterHoldToken == holdToken) _shutterHoldToken = 0;
        if (!_correctionAttempted) {
          // The last rendered image is still the raw, striped one; drop it so
          // the loading screen stays until the first corrected frame. (Not
          // disposed here: a pending paint may still hold it.)
          image = null;
        }
        _correctionAttempted = true;
        _shutterReleased
          ..reset()
          ..start();
        busy = false;
        if (streaming) {
          status = streamStalled
              ? 'Camera stream stalled'
              : (calibrationError ?? 'Streaming');
        }
        notifyListeners();
      }
    }
  }

  static Int32List _diff(Uint16List a, Uint16List b) {
    final Int32List out = Int32List(a.length);
    for (int i = 0; i < a.length; i++) {
      out[i] = a[i] - b[i];
    }
    return out;
  }

  /// V2 frames drift as the camera warms up. Take a new reference when the
  /// sensor temperature moved, or after a while: every minute during the
  /// first five minutes, every three minutes after that.
  void _maybeReNuc(T2sFrame f) {
    if (!autoShutter ||
        busy ||
        correction == null ||
        settings.revision != HardwareRevision.v2) {
      return;
    }
    final T2sMetadata? meta = f.meta;
    if (meta == null) return;
    final double fpa = meta.fpaTemp(f.profile!);
    final Duration interval = _connectedFor.elapsed < const Duration(minutes: 5)
        ? const Duration(minutes: 1)
        : const Duration(minutes: 3);
    final bool fpaMoved =
        _correctionFpa.isFinite && (fpa - _correctionFpa).abs() > reNucFpaDelta;
    final bool tooOld = _correctionAge.elapsed > interval;
    // While the camera warms up right after plugging in, the sensor moves
    // fast; never click the shutter more often than this.
    final bool tooSoon = _correctionAge.elapsed < minReNucInterval;
    if (!tooSoon && (fpaMoved || tooOld)) {
      log(
        'Auto shutter correction (${fpaMoved ? 'sensor ${_correctionFpa.toStringAsFixed(2)} → ${fpa.toStringAsFixed(2)} °C' : 'after ${_correctionAge.elapsed.inSeconds} s'})',
      );
      unawaited(runShutterCorrection());
    }
  }

  void setAnchorToModel(bool value) {
    anchorToModel = value;
    log('Shutter anchor: ${value ? 'model level' : 'reference mean'}');
  }

  Future<void> setAutoShutter(bool value) async {
    autoShutter = value;
    log('Auto shutter correction ${value ? 'on' : 'off'}');
    final SharedPreferences prefs = await SharedPreferences.getInstance();
    await prefs.setBool('autoShutter', value);
  }

  void clearShutterCorrection() {
    correction = null;
    log('Shutter correction cleared');
  }

  // ---------------------------------------------------------------------
  // Model settings and calibration
  // ---------------------------------------------------------------------

  void setRevision(HardwareRevision revision) {
    _manualRevision = true;
    _revisionPending = false;
    settings = settings.copyWith(revision: revision);
    log('Model revision set to ${revision.name}');
    _loadCalibration();
  }

  void setShutterSource(ShutterSource source) {
    _manualShutterSource = true;
    settings = settings.copyWith(shutterSource: source);
    log('Shutter temperature source: ${source.name}');
    _loadCalibration();
  }

  void setDisplaySource(DisplaySource source) {
    _resetExposure();
    displaySource = source;
    _reRenderCurrent();
    notifyListeners();
  }

  Future<void> _syncActivePaletteLut() async {
    final Palette target = activePalette;
    final int gen = ++_lutLoadGen;
    if (target.lutImage case final ui.Image ready) {
      paletteLutImage = ready;
      return;
    }
    // A pending paint may still hold the previous texture.
    try {
      final ui.Image lut = await target.loadLutImage();
      if (_disposed) return;
      if (gen == _lutLoadGen && activePalette == target) {
        paletteLutImage = lut;
        notifyListeners();
      }
    } catch (e) {
      debugPrint('[probe] Palette LUT load failed: $e');
    }
  }

  Future<void> setPalette(Palette p) async {
    _palette = Palette.all.firstWhere(
      (Palette base) => base.name == p.name,
      orElse: () => palette,
    );
    final String name = palette.name;
    final Future<void> lutReady = _syncActivePaletteLut();
    _reRenderCurrent();
    notifyListeners();
    final SharedPreferences prefs = await SharedPreferences.getInstance();
    await prefs.setString('palette', name);
    await lutReady;
  }

  Future<void> setHighlightSpan(double value, {bool persist = true}) async {
    final double span = _normalizeHighlightSpan(value);
    Future<void>? lutReady;
    if (highlightSpan != span) {
      _highlightSpan = span;
      if (span > 0) _lastHighlightSpan = span;
      lutReady = _syncActivePaletteLut();
      _reRenderCurrent();
      notifyListeners();
    }
    if (persist) {
      final SharedPreferences prefs = await SharedPreferences.getInstance();
      await prefs.setDouble('highlightSpan', span);
    }
    await lutReady;
  }

  Future<void> toggleHighlight() =>
      setHighlightSpan(highlightSpan > 0 ? 0.0 : _lastHighlightSpan);

  Future<void> rotate() async {
    quarterTurns = (quarterTurns + 1) % 4;
    notifyListeners();
    final SharedPreferences prefs = await SharedPreferences.getInstance();
    await prefs.setInt('quarterTurns', quarterTurns);
  }

  void setPoint((int, int)? p) {
    point = p;
    notifyListeners();
  }

  String get _calibrationKey => _calibrationFor(resolvedSerial.serial);
  String _calibrationFor(String serial) {
    final UvcUsbDevice? d = device;
    final String unit = d == null
        ? 'unknown'
        : '${usbId(d.vendorId, d.productId)}.$serial';
    return 'calibration.$unit.${settings.revision.name}.'
        '${settings.shutterSource.name}';
  }

  String get _flatFieldKey => _flatFieldFor(resolvedSerial.serial);
  String _flatFieldFor(String serial) {
    final UvcUsbDevice? d = device;
    return d == null
        ? 'flatField.unknown'
        : 'flatField.${usbId(d.vendorId, d.productId)}.$serial';
  }

  Future<void> _loadFlatField() async {
    final int gen = _connectGen;
    final SharedPreferences prefs = await SharedPreferences.getInstance();
    if (!_isCurrent(gen)) return;
    final String? json =
        _read(_flatFieldKey, () => prefs.getString(_flatFieldKey)) ??
        _read(_flatFieldFor(''), () => prefs.getString(_flatFieldFor('')));
    flatField = null;
    if (json == null || json.isEmpty) return;
    flatField = _read('flat field', () {
      final m = jsonDecode(json) as Map<String, dynamic>;
      final w = m['w'] as int, h = m['h'] as int;
      final coeff = m['c'] as List;
      if (w < 2 ||
          h < 2 ||
          w > 1024 ||
          h > 1024 ||
          coeff.length != 15 ||
          coeff.any((v) => v is! num || !v.isFinite)) {
        throw const FormatException();
      }
      return FlatField.fromCoefficients(w, h, [
        for (final v in coeff) (v as num).toDouble(),
      ]);
    });
    if (flatField == null) return;
    log('Loaded lens shading correction');
  }

  Future<void> resetFlatField() async {
    flatField = null;
    final SharedPreferences prefs = await SharedPreferences.getInstance();
    // A per-device tombstone prevents resurrecting a shared legacy map.
    await prefs.setString(_flatFieldKey, '');
    log('Lens shading correction removed');
  }

  /// Measures the lens shading on a uniform surface. Returns a message for
  /// the user.
  Future<String> calibrateFlatField() async {
    if (_disposed || !streaming || frame == null) return 'No camera image';
    if (coldPreview) return 'Cold preview · temperatures paused';
    if (busy) return 'Camera is busy';
    final int gen = _connectGen;
    if (settings.revision == HardwareRevision.v2) {
      await runShutterCorrection();
      if (!_isCurrent(gen) || !streaming) return 'Camera disconnected';
      await Future<void>.delayed(const Duration(milliseconds: 1200));
      if (!_isCurrent(gen) || !streaming) return 'Camera disconnected';
    }
    if (busy) return 'Camera is busy';
    busy = true;
    status = 'Measuring lens shading…';
    notifyListeners();
    try {
      final List<Uint16List> frames = <Uint16List>[];
      final Stopwatch sw = Stopwatch()..start();
      _collectingFlatField = true;
      Uint16List? last;
      while (_isCurrent(gen) &&
          streaming &&
          frames.length < 25 &&
          sw.elapsed < const Duration(seconds: 6)) {
        await Future<void>.delayed(const Duration(milliseconds: 40));
        if (!_isCurrent(gen) || !streaming) return 'Camera disconnected';
        if (coldPreview) return 'Cold preview · temperatures paused';
        final Uint16List? c = _preFlatCounts;
        if (c == null || identical(c, last)) continue;
        last = c;
        frames.add(c);
      }
      _collectingFlatField = false;
      _preFlatCounts = null;
      final T2sFrame? f = frame;
      if (frames.length < 10 || f == null) return 'Not enough frames';
      final FlatField? ff = FlatField.fit(frames, f.width, f.height);
      if (ff == null) return 'Could not fit the shading';
      flatField = ff;
      final SharedPreferences prefs = await SharedPreferences.getInstance();
      if (!_isCurrent(gen) || !streaming) return 'Camera disconnected';
      await prefs.setString(
        _flatFieldKey,
        jsonEncode(<String, Object>{
          'w': ff.width,
          'h': ff.height,
          'c': ff.coefficients,
        }),
      );
      if (!_isCurrent(gen) || !streaming) return 'Camera disconnected';
      // Express the correction in °C around the current centre level.
      final TemperatureTable? t = table;
      String size = '${ff.maxOffset.toStringAsFixed(0)} counts';
      if (t != null && processedCounts != null) {
        final int centre = _spotCount(processedCounts!, f.width, f.height, (
          f.width ~/ 2,
          f.height ~/ 2,
        ));
        final double dT =
            (t.lookup(centre + ff.maxOffset.round()) - t.lookup(centre)).abs();
        if (dT.isFinite) size = '${dT.toStringAsFixed(1)} °C';
      }
      log(
        'Lens shading measured from ${frames.length} frames, '
        'largest correction $size',
      );
      return 'Lens shading corrected (up to $size at the edges)';
    } finally {
      if (_isCurrent(gen)) {
        _collectingFlatField = false;
        _preFlatCounts = null;
        busy = false;
        if (streaming) {
          status = streamStalled ? 'Camera stream stalled' : 'Streaming';
        }
        notifyListeners();
      }
    }
  }

  Future<void> _loadCalibration() async {
    final int gen = _connectGen;
    await _loadFlatField();
    if (!_isCurrent(gen)) return;
    final SharedPreferences prefs = await SharedPreferences.getInstance();
    if (!_isCurrent(gen)) return;
    final String? json =
        _read(_calibrationKey, () => prefs.getString(_calibrationKey)) ??
        _read(_calibrationFor(''), () => prefs.getString(_calibrationFor('')));
    double shutterOffset = 0;
    double userOffset = 0;
    if (json != null) {
      final offsets = _read('calibration', () {
        final m = jsonDecode(json) as Map<String, dynamic>;
        final a = (m['shutterOffset'] as num?)?.toDouble() ?? 0.0;
        final b = (m['userOffset'] as num?)?.toDouble() ?? 0.0;
        if (!a.isFinite || !b.isFinite) throw const FormatException();
        return (a, b);
      });
      if (offsets != null) (shutterOffset, userOffset) = offsets;
    }
    settings = settings.copyWith(
      shutterOffset: shutterOffset,
      userOffset: userOffset,
    );
    notifyListeners();
  }

  Future<void> _saveCalibration() async {
    final SharedPreferences prefs = await SharedPreferences.getInstance();
    await prefs.setString(
      _calibrationKey,
      jsonEncode(<String, double>{
        'shutterOffset': settings.shutterOffset,
        'userOffset': settings.userOffset,
      }),
    );
  }

  /// One-point calibration: makes the measured spot (tap point, else the
  /// centre) read [knownCelsius].
  Future<void> calibrateTo(double knownCelsius) async {
    if (coldPreview) return;
    final T2sFrame? f = frame;
    final Uint16List? counts = processedCounts;
    if (f == null || counts == null) return;
    final (int, int) at = point ?? (f.width ~/ 2, f.height ~/ 2);
    final int count = _spotCount(counts, f.width, f.height, at);
    if (settings.revision == HardwareRevision.v2 && f.meta != null) {
      final double? solved = solveShutterOffset(
        meta: f.meta!,
        profile: f.profile!,
        settings: settings,
        count: count,
        targetCelsius: knownCelsius,
      );
      if (solved == null) {
        log(
          'Calibration failed: model gives no value (NaN). '
          'Write default parameters first.',
        );
        return;
      }
      settings = settings.copyWith(shutterOffset: solved, userOffset: 0);
      log(
        'Calibrated: shutterOffset=${solved.toStringAsFixed(2)} '
        'for ${knownCelsius.toStringAsFixed(1)} °C at $at',
      );
    } else {
      final double current = f.meta == null
          ? count.clamp(0, kTableSize - 1) / kLinearCountsPerC - kLinearOffsetC
          : TemperatureModel.from(
              f.meta!,
              f.profile!,
              settings.copyWith(userOffset: 0),
            ).evaluate(count);
      if (current.isNaN) {
        log('Calibration failed: model gives no value (NaN).');
        return;
      }
      settings = settings.copyWith(userOffset: knownCelsius - current);
      log('Calibrated: userOffset=${settings.userOffset.toStringAsFixed(2)}');
    }
    await _saveCalibration();
    notifyListeners();
  }

  Future<void> resetCalibration() async {
    settings = settings.copyWith(shutterOffset: 0, userOffset: 0);
    await _saveCalibration();
    log('Calibration reset');
  }

  // ---------------------------------------------------------------------
  // Frame loop
  // ---------------------------------------------------------------------

  void _startPolling() {
    _streamStartedAt = _now();
    if (!pollingPaused) _resumePolling();
  }

  void _resumePolling() {
    _grace = _elapsed;
    _fpsWatch
      ..reset()
      ..start();
    _fpsFrames = 0;
    _pollTimer = Timer.periodic(
      const Duration(milliseconds: 40),
      (_) => _poll(),
    );
  }

  void _watchStream(Duration now) {
    if (_rendering && now - _renderStarted! >= _stallTimeout) {
      _invalidateRender();
    }
    if (busy ||
        calibrationPending ||
        _holdShutter ||
        _coldGuard.sending ||
        (_v1ReadyAt != null && now < _v1ReadyAt!) ||
        (_exposureResume != null && _connectedFor.elapsed < _exposureResume!) ||
        (_shutterReleased.isRunning &&
            _shutterReleased.elapsed < const Duration(milliseconds: 800))) {
      _grace = now;
      return;
    }
    if (streamStalled || now - _grace < _stallTimeout) return;
    bool expired(Duration? time) => time == null || now - time >= _stallTimeout;
    final stage = expired(_delivered)
        ? 'delivery'
        : expired(_decoded)
        ? 'decode'
        : expired(_published)
        ? 'publication'
        : null;
    if (stage == null) return;
    // Only the bounded wait for an initial high grants publication grace.
    if (stage == 'publication' &&
        _heldColdFrame &&
        now - (_published ?? _grace) < _stallTimeout + T2ColdGuard.maxHold) {
      return;
    }
    unawaited(rawCapture.stop());
    streamStalled = true;
    fps = 0;
    status = 'Camera stream stalled';
    log('Stream stalled at $stage for ${_stallTimeout.inMilliseconds} ms');
  }

  void _poll() {
    final now = _elapsed;
    _watchStream(now);
    if (!streaming || _disposed || pollingPaused) return;
    final UvcRawFrame? raw = _camera.copyLatestRawFrame();
    if (raw == null || raw.sequence == _lastSequence) return;
    _delivered = now;
    if (!_skipGap && _lastSequence >= 0 && raw.sequence > _lastSequence + 1) {
      sequenceGaps += raw.sequence - _lastSequence - 1;
    }
    _lastSequence = raw.sequence;
    framesReceived++;
    _fpsFrames++;
    if (_fpsWatch.elapsedMilliseconds > 1000) {
      fps = streamStalled
          ? 0
          : _fpsFrames * 1000 / _fpsWatch.elapsedMilliseconds;
      _fpsFrames = 0;
      _fpsWatch
        ..reset()
        ..start();
    }
    lastFrameInfo =
        'format ${raw.frameFormat}, ${raw.width}x${raw.height}, '
        '${raw.bytes.length} bytes, seq ${raw.sequence}';
    final T2sFrame? decoded = family == CameraFamily.tiny1c
        ? T2sFrame.decodeTiny1c(raw.bytes, raw.width, raw.height)
        : T2sFrame.decode(raw.bytes, raw.width, raw.height);
    if (decoded == null) {
      undecodableFrames++;
      if (undecodableFrames == 1 || undecodableFrames % 100 == 0) {
        log('Cannot decode frame: $lastFrameInfo');
      }
      return;
    }
    if (rawCapture.accepting) {
      final meta = decoded.meta;
      rawCapture.add(
        (
          micros: _now().microsecondsSinceEpoch,
          sequence: raw.sequence,
          bytes: decoded.rawBytes,
        ),
        raw.width,
        raw.height,
        {
          'protocol': family.name,
          'format': raw.frameFormat,
          'camera': cameraName,
          'serial': resolvedSerial.serial,
          'revision': settings.revision.name,
          'imageHeight': decoded.height,
          'telemetry': meta?.toJson().map(
            (k, v) => MapEntry(k, v is double && !v.isFinite ? null : v),
          ),
          'fpaTemp': decoded.profile == null
              ? null
              : meta?.fpaTemp(decoded.profile!),
          'palette': palette.name,
          'superResolution': enhanceMode.name,
          'plateauHe': plateauHe,
          'maxSlope': _plateau.maxSlope,
          'highlightSpan': highlightSpan,
        },
      );
    }
    if (pollingPaused) return;
    if (_skipGap) {
      _skipGap = false;
      _decoded = null;
      if (_exposureTime != null) {
        _exposureTime = now - const Duration(milliseconds: 40);
      }
    }
    // A skipped latest-slot sequence is normal. Reset only after a real
    // interruption, and otherwise integrate the actual time between frames.
    if (_decoded != null &&
        now - _decoded! >= const Duration(milliseconds: 500)) {
      _interruptColdPreview();
      _resetExposure();
    }
    _decoded = now;
    _consecutiveStreamErrors = 0;
    if (_coldGuard.sending) return;
    if (_v1ReadyAt != null && now < _v1ReadyAt!) return;
    _v1ReadyAt = null;
    final action = _coldAction(decoded);
    _heldColdFrame = action == ColdAction.hold;
    if (_heldColdFrame || action == ColdAction.shutter) return;
    // Keep frame and both RAW exporters on the untouched sensor snapshot.
    Uint16List? preview;
    if (coldPreview) {
      final recovery = _coldRecovery ??= T2ColdRecoverer();
      if (action == ColdAction.recover) {
        preview = recovery.low(decoded.counts, previous: frame?.counts);
      } else if (_coldGuard.highPhase) {
        preview = recovery.high(decoded.counts);
      } else {
        preview = recovery.unpaired(decoded.counts);
      }
    }
    final firstSerial =
        resolvedSerial.isEmpty &&
        (decoded.meta?.serialNumber.isNotEmpty ?? false);
    frame = decoded;
    if (firstSerial) unawaited(_loadCalibration());
    _process(decoded, preview);
  }

  // Decide before replacing frame/table/stats, so a held frame is coherent
  // even if the user changes palette or takes a snapshot between UVC polls.
  ColdAction _coldAction(T2sFrame f) {
    final meta = f.meta;
    final wasCold = coldPreview;
    if (meta == null ||
        f.width != 256 ||
        f.height != 192 ||
        knownModel?.usbId != '1514:0001' ||
        knownModel?.revision != HardwareRevision.v1 ||
        settings.revision != HardwareRevision.v1 ||
        settings.range != MeasurementRange.normal) {
      if (wasCold) {
        _coldGuard.reset();
        _coldRecovery = null;
        _resetExposure();
        _overlayChanged();
      }
      return ColdAction.normal;
    }
    if (!wasCold &&
        (meta.fpaRaw < T2ColdGuard.coldStart ||
            meta.shutterRaw < 2400 ||
            meta.shutterRaw > 3600)) {
      _coldGuard.resetTemporal();
      return ColdAction.normal;
    }
    if (wasCold &&
        _shutterReleased.isRunning &&
        _shutterReleased.elapsed < const Duration(milliseconds: 800)) {
      return ColdAction.shutter;
    }
    // Approximate the whole-scene mean on a strided grid, never a single
    // pixel (a moving bird must not switch the phase).
    int sum = 0, n = 0;
    for (int i = 0; i < f.counts.length; i += 61) {
      sum += f.counts[i];
      n++;
    }
    final mean = sum / n;
    final action = _coldGuard.update(
      fpaRaw: meta.fpaRaw,
      shutterRaw: meta.shutterRaw,
      mean: mean,
      fpaAverage: meta.fpaAverage,
      now: _elapsed,
      allowShutter: _correctionAttempted && autoShutter && !busy,
    );
    if (coldPreview != wasCold) {
      if (!coldPreview) _coldRecovery = null;
      _resetExposure();
      _hotTarget = _coldTarget = null;
      hotMarker = coldMarker = null;
      _overlayChanged();
      log(
        'T2 cold preview ${coldPreview ? "on" : "off"} '
        'raw=${meta.fpaRaw} mean=${mean.round()} held=$_coldHeld',
      );
    }
    if (const bool.fromEnvironment('BIRD_COLD_TRACE') && coldPreview) {
      debugPrint(
        '[probe] cold seq=$_lastSequence raw=${meta.fpaRaw} '
        'shutter=${meta.shutterRaw} mean=${mean.round()} action=${action.name}',
      );
    }
    if (action == ColdAction.hold) _coldHeld++;
    if (action == ColdAction.shutter && autoShutter && !busy) {
      unawaited(triggerShutter());
    }
    return action;
  }

  /// Count-to-°C table for a frame: the radiometric model for Xtherm
  /// cameras, a plain linear table for cameras that deliver temperatures.
  TemperatureTable _tableFor(T2sFrame f, ModelSettings s) {
    final key = f.meta == null
        ? TemperatureTableKey.linear(s)
        : TemperatureTableKey.radiometric(f.meta!, f.profile!, s);
    if (key == _tableCacheKey) return _cachedTable!;
    final result = f.meta == null
        ? TemperatureTable.linear(s)
        : TemperatureTable.build(f.meta!, f.profile!, s);
    _tableCacheKey = key;
    _cachedTable = result;
    tableBuildCount++;
    return result;
  }

  void _maybeApplyMetadataFallback(T2sMetadata meta) {
    final ModelSettings? next = checkMetadataV1Fallback(
      meta,
      settings,
      manualRevision: _manualRevision,
      manualShutterSource: _manualShutterSource,
      alreadyTriggered: _metadataFallbackTriggered,
    );
    if (next == null) return;
    _metadataFallbackTriggered = true;
    _revisionPending = false;
    settings = next;
    log(
      'Metadata plausibility fallback: '
      'shutterTempV2=${meta.shutterTempV2.toStringAsFixed(2)} °C out of range '
      'while shutterTempV1=${meta.shutterTempV1.toStringAsFixed(2)} °C is plausible; '
      'switched to v1 + register',
    );
    unawaited(_loadCalibration());
  }

  bool _meterDisplay(
    T2sFrame f,
    Uint16List shown,
    TemperatureTable t,
    bool showTemp,
  ) {
    final relative = coldPreview;
    final histogram = _histogram;
    final n = f.width * f.height;
    final now = _elapsed;
    final suspended =
        _exposureResume != null && _connectedFor.elapsed < _exposureResume!;
    final unsettled =
        _holdShutter ||
        _v1ReadyAt != null ||
        (!relative &&
            family == CameraFamily.xtherm &&
            settings.revision == HardwareRevision.v1 &&
            !_correctionAttempted);

    final usePlateau = plateauHe && !relative && !unsettled && !suspended;
    final (lowCount, highCount) = relative
        ? (_percentile(histogram, n, .02), _percentile(histogram, n, .995))
        : _meter.measure(
            shown,
            f.width,
            f.height,
            t,
            temperature: showTemp,
            equalize: usePlateau,
            zoom: zoomFactor,
            center: layout.crosshairPos,
          );
    final dt = _exposureTime == null
        ? 0.04
        : (now - _exposureTime!).inMicroseconds / 1e6;
    if (!suspended && !unsettled && !relative) _exposureTime = now;

    double low = !showTemp
        ? lowCount.toDouble()
        : _meter.samples == 0
        ? 0
        : t.lookup(lowCount);
    double high = !showTemp
        ? highCount.toDouble()
        : _meter.samples == 0
        ? minSpan
        : t.lookup(highCount);
    final minimum = showTemp
        ? minSpan
        : math.max(1.0, minSpan * kLinearCountsPerC);
    if (low > high) (low, high) = (high, low);
    final double rawSpan = high - low;
    if (relative) {
      // Follow shifts in DC immediately, but integrate the contrast limits
      // relative to that anchor so clipped sky cannot pump the exposure.
      final anchor = (_percentile(histogram, n, .35) +
              _percentile(histogram, n, .50) +
              _percentile(histogram, n, .65) +
              _percentile(histogram, n, .80)) / 4;
      final lo = lowCount - anchor, hi = highCount - anchor;
      final prevLo = _coldLoOff ?? lo, prevHi = _coldHiOff ?? hi;
      _coldLoOff = prevLo + .06 * (lo - prevLo);
      _coldHiOff = prevHi + .06 * (hi - prevHi);
      low = anchor + _coldLoOff!;
      high = anchor + _coldHiOff!;
      final padding = math.max(0.0, (120 - (high - low)) / 2);
      low -= padding;
      high += padding;
    } else if (showTemp && fixedScale && fixedMax > fixedMin) {
      low = fixedMin;
      high = fixedMax;
    } else if (high - low < minimum) {
      final double mid = (high + low) / 2;
      low = mid - minimum / 2;
      high = mid + minimum / 2;
    }
    if (usePlateau && showTemp && !fixedScale) {
      high += .04 * (high - low);
      (low, high) = _meter.smooth(low, high, dt);
    }
    if (!relative && !showTemp) {
      low = low.floorToDouble();
      high = high.ceilToDouble();
    }
    scaleLow = low;
    scaleHigh = high;

    Float32List? toneCurve;
    if (usePlateau) {
      if (showTemp) {
        toneCurve = _plateau.updateFromTemperatureHistogram(
          countHistogram: _meter.histogram,
          information: _meter.information,
          dt: dt,
          headroom:
              ddeStrength > .001 &&
              enhanceMode == EnhanceMode.bird,
          table: t,
          loTemp: low,
          hiTemp: high,
          rawSpan: rawSpan,
          minSpan: minSpan,
        );
      } else {
        toneCurve = _plateau.updateFromCounts(
          counts: shown,
          histogram: _meter.histogram,
          loCount: low.round(),
          hiCount: high.round(),
          dt: dt,
          rawSpan: rawSpan,
          minSpan: minimum,
        );
      }
      _lastToneCurve = toneCurve;
    } else {
      _lastToneCurve = null;
    }

    return !unsettled && !suspended;
  }

  void _process(T2sFrame f, Uint16List? preview) {
    // While the shutter is closed the picture shows only the shutter; keep
    // the last image on screen like commercial cameras do.
    if (_holdShutter ||
        _shutterReleased.isRunning &&
            _shutterReleased.elapsed < const Duration(milliseconds: 800)) {
      return;
    }
    _shutterReleased.stop();
    final T2sMetadata? frameMeta = f.meta;
    if (frameMeta != null) {
      _maybeApplyMetadataFallback(frameMeta);
    }
    _maybeReNuc(f);
    final TemperatureTable t = _tableFor(f, settings);
    table = t;
    final int n = f.width * f.height;
    final ff = flatField;
    final useFlatField =
        flatFieldEnabled &&
        ff != null &&
        ff.width == f.width &&
        ff.height == f.height;
    final bool useCorrection =
        settings.revision == HardwareRevision.v2 &&
        correction != null &&
        correction!.width == f.width &&
        correction!.height == f.height;
    if ((useCorrection || useFlatField) && _processedScratch.length != n) {
      _processedScratch = Uint16List(n);
    }
    // Anchor the closed-shutter level where the model expects the shutter
    // temperature, instead of at the drifting reference mean.
    Uint16List counts = useCorrection
        ? correction!.apply(
            f.counts,
            out: _processedScratch,
            level: anchorToModel ? t.shutterLevel : null,
          )
        : preview ?? f.counts;
    // Calibration retains samples across awaits. Copy before in-place shading.
    _preFlatCounts = _collectingFlatField ? Uint16List.fromList(counts) : null;
    if (useFlatField) {
      counts = ff.apply(counts, out: _processedScratch);
    }
    processedCounts = counts;
    if (focusAssistEnabled) {
      _focusMeter.update(
        counts,
        f.width,
        f.height,
        layout.crosshairPos,
        zoomFactor: zoomFactor,
      );
    }
    final alt = f.meta == null
        ? null
        : TemperatureModel.from(
            f.meta!,
            f.profile!,
            settings.copyWith(
              shutterSource: settings.shutterSource == ShutterSource.register
                  ? ShutterSource.fpa
                  : ShutterSource.register,
            ),
          );

    final bool relative = coldPreview;
    final bool showTemp =
        !relative && displaySource == DisplaySource.temperature;
    int valid = 0;
    int minC = 1 << 30;
    int maxC = -1;
    int minI = 0;
    int maxI = 0;
    double sum = 0;
    double sumSq = 0;
    final histogram = _histogram;
    if (relative) histogram.fillRange(0, kTableSize, 0);
    for (int i = 0; i < n; i++) {
      final int v = counts[i].clamp(0, kTableSize - 1);
      sum += v;
      sumSq += v.toDouble() * v;
      if (!relative && !t.values[v].isFinite) continue;
      if (relative) histogram[v]++;
      valid++;
      if (v < minC) {
        minC = v;
        minI = i;
      }
      if (v > maxC) {
        maxC = v;
        maxI = i;
      }
    }
    final double mean = sum / n;
    final double std = math.sqrt(math.max(0, sumSq / n - mean * mean));

    if (valid == 0) minC = maxC = counts.first;
    final shown = !relative && displaySource == DisplaySource.rawCounts
        ? f.counts
        : counts;
    final ready = _meterDisplay(f, shown, t, showTemp);
    final low = scaleLow, high = scaleHigh;
    final toneCurve = _lastToneCurve;
    _trackExtremes(counts, f.width, t, maxI, minI);
    final (int, int) center = (f.width ~/ 2, f.height ~/ 2);
    final int centerCount = _spotCount(counts, f.width, f.height, center);
    final centerAlt = alt?.evaluate(centerCount) ?? t.lookup(centerCount);
    int? pointCount;
    if (point != null) {
      pointCount = _spotCount(counts, f.width, f.height, point!);
    }

    stats = FrameStats(
      minCount: minC,
      maxCount: maxC,
      meanCount: mean,
      stdDev: std,
      centerCount: centerCount,
      minTemp: relative ? double.nan : t.lookup(minC),
      maxTemp: relative ? double.nan : t.lookup(maxC),
      centerTemp: relative ? double.nan : t.lookup(centerCount),
      centerTempAlt: relative ? double.nan : centerAlt,
      pointTempAlt: relative || pointCount == null
          ? null
          : alt?.evaluate(pointCount) ?? t.lookup(pointCount),
      pointCount: pointCount,
      pointTemp: relative || pointCount == null ? null : t.lookup(pointCount),
      hottest: (maxI % f.width, maxI ~/ f.width),
      coldest: (minI % f.width, minI ~/ f.width),
      nanCount: t.nanCount,
      scaleLow: low,
      scaleHigh: high,
    );

    if (framesReceived - _lastStatsFrame >= 75) {
      _lastStatsFrame = framesReceived;
      final int ticksNow = frameTick.value;
      final T2sMetadata? meta = f.meta;
      final String detail = meta == null
          ? 'family=${family.name} '
          : 'fpa=${meta.fpaTemp(f.profile!).toStringAsFixed(2)} '
                'shutterRaw=${meta.shutterRaw} '
                'shutterV2=${meta.shutterTempV2.toStringAsFixed(2)} '
                'cal00=${meta.cal00} '
                'level=${t.shutterLevel.toStringAsFixed(0)} '
                'refMean=${correction?.referenceMean.toStringAsFixed(0)} '
                'eps=${meta.emissivity.toStringAsFixed(3)} ';
      final readings = relative
          ? ''
          : 'centre=${t.lookup(centerCount).toStringAsFixed(2)}C '
                'centreAlt=${centerAlt.toStringAsFixed(2)}C '
                'min=${t.lookup(minC).toStringAsFixed(1)} '
                'max=${t.lookup(maxC).toStringAsFixed(1)} ';
      debugPrint(
        '[probe] stats fps=${fps.toStringAsFixed(1)} '
        'rendered=${frameTick.value - _ticksAtLastStats} gaps=$sequenceGaps skipped=$skippedLiveRenders '
        'cold=$relative held=$_coldHeld '
        'mean=${mean.toStringAsFixed(0)} std=${std.toStringAsFixed(1)} '
        'structure=${blockStdDev(counts, f.width, f.height).toStringAsFixed(1)} '
        '$readings'
        '$detail'
        'corr=${correction != null} rev=${settings.revision.name}',
      );
      _ticksAtLastStats = ticksNow;
    }

    if (!ready) return;
    _source++;
    _sourceTime = _decoded;
    if (_rendering) skippedLiveRenders++;
    _render(
      shown,
      f.width,
      f.height,
      t,
      showTemp,
      low,
      high,
      toneCurve: toneCurve,
    );
  }

  /// Moves the hottest/coldest markers: a new extreme only takes over when
  /// it beats the current spot by [markerHysteresis], and the drawn
  /// position glides towards its target.
  void _trackExtremes(
    Uint16List counts,
    int width,
    TemperatureTable t,
    int maxIndex,
    int minIndex,
  ) {
    double tempAt((int, int) p) {
      final v = counts[p.$2 * width + p.$1];
      return coldPreview ? v.toDouble() : t.lookup(v);
    }

    final (int, int) newHot = (maxIndex % width, maxIndex ~/ width);
    final (int, int) newCold = (minIndex % width, minIndex ~/ width);
    final (int, int)? hot = _hotTarget;
    if (hot == null ||
        tempAt(hot).isNaN ||
        tempAt(newHot) - tempAt(hot) > markerHysteresis) {
      _hotTarget = newHot;
    }
    final (int, int)? cold = _coldTarget;
    if (cold == null ||
        tempAt(cold).isNaN ||
        tempAt(cold) - tempAt(newCold) > markerHysteresis) {
      _coldTarget = newCold;
    }
    hotMarker = _glide(hotMarker, _hotTarget!);
    coldMarker = _glide(coldMarker, _coldTarget!);
  }

  static (double, double) _glide((double, double)? from, (int, int) to) {
    if (from == null) return (to.$1.toDouble(), to.$2.toDouble());
    return (
      from.$1 + (to.$1 - from.$1) * markerSmoothing,
      from.$2 + (to.$2 - from.$2) * markerSmoothing,
    );
  }

  int _percentile(Uint32List histogram, int total, double q) {
    final int target = math.min(total - 1, (total * q).round());
    int acc = 0;
    for (int i = 0; i < histogram.length; i++) {
      acc += histogram[i];
      if (acc > target) return i;
    }
    return histogram.length - 1;
  }

  /// Mean count of the 3x3 neighbourhood around [at].
  int _spotCount(Uint16List counts, int w, int h, (int, int) at) {
    int sum = 0;
    int k = 0;
    for (int dy = -1; dy <= 1; dy++) {
      for (int dx = -1; dx <= 1; dx++) {
        final int x = (at.$1 + dx).clamp(0, w - 1);
        final int y = (at.$2 + dy).clamp(0, h - 1);
        sum += counts[y * w + x];
        k++;
      }
    }
    return sum ~/ k;
  }

  void _render(
    Uint16List counts,
    int w,
    int h,
    TemperatureTable t,
    bool byTemperature,
    double lo,
    double hi, {
    Float32List? toneCurve,
  }) {
    if (pollingPaused || _rendering) return;
    final Palette renderPalette = activePalette;
    final Uint32List colors = renderPalette.rgba;
    // _rendering protects both buffers until all image callbacks finish.
    if (_rgbaScratch.length != w * h) _rgbaScratch = Uint32List(w * h);
    final pixels = _rgbaScratch;
    final bool buildScalar = enhanceEnabled && enhanceProgram != null;
    if (buildScalar && _scalarScratch.length != w * h) {
      _scalarScratch = Uint32List(w * h);
    }
    final scalarPixels = buildScalar ? _scalarScratch : null;
    if (byTemperature) {
      final double span = math.max(hi - lo, 0.5);
      if (enhanceMode == EnhanceMode.bird && ddeStrength > .001) {
        final int n = w * h;
        if (_tempScratch.length < n) {
          _tempScratch = Float32List(n);
          _normScratch = Float32List(n);
          _noise = Float32List(n);
        }
        final Float32List temps = _tempScratch;
        final Float32List norms = _normScratch;
        for (int i = 0; i < n; i++) {
          final c = counts[i].clamp(0, kTableSize - 1);
          temps[i] = t.values[c];
          _noise[i] = _meter.sigma[c];
        }
        _ddeFilter.enhanceBirdToNormalized(
          temps: temps,
          noise: _noise,
          width: w,
          height: h,
          loTemp: lo,
          hiTemp: hi,
          strength: ddeStrength,
          toneCurve: toneCurve,
          outNormalized: norms,
        );
        for (int i = 0; i < n; i++) {
          final double norm = norms[i];
          if (norm.isNaN) {
            pixels[i] = 0xFF000000;
            if (scalarPixels != null) scalarPixels[i] = packScalar16(null);
          } else {
            pixels[i] = colors[(norm * 255.0).round().clamp(0, 255)];
            if (scalarPixels != null) scalarPixels[i] = packScalar16(norm);
          }
        }
      } else {
        // Colour and 16-bit packed scalar per count, then per pixel.
        final lut = _colorLut;
        final Uint32List? scalarLut = buildScalar ? _scalarLut : null;
        for (int c = 0; c < kTableSize; c++) {
          final double temp = t.values[c];
          if (temp.isNaN) {
            lut[c] = 0xFF000000;
            if (scalarLut != null) scalarLut[c] = packScalar16(null);
          } else {
            double norm = ((temp - lo) / span).clamp(0.0, 1.0);
            if (toneCurve != null) {
              norm = PlateauEqualizer.evaluateCurve(toneCurve, norm);
            }
            lut[c] = colors[(norm * 255.0).round().clamp(0, 255)];
            if (scalarLut != null) scalarLut[c] = packScalar16(norm);
          }
        }
        for (int i = 0; i < w * h; i++) {
          final int idx = counts[i].clamp(0, kTableSize - 1);
          pixels[i] = lut[idx];
          if (scalarPixels != null) scalarPixels[i] = scalarLut![idx];
        }
      }
    } else {
      final loC = lo.round(), hiC = hi.round();
      final double span = math.max(1, hiC - loC).toDouble();
      for (int i = 0; i < w * h; i++) {
        double norm = ((counts[i] - loC) / span).clamp(0.0, 1.0);
        if (toneCurve != null) {
          norm = PlateauEqualizer.evaluateCurve(toneCurve, norm);
        }
        pixels[i] = colors[(norm * 255.0).round().clamp(0, 255)];
        if (scalarPixels != null) scalarPixels[i] = packScalar16(norm);
      }
    }
    final connection = _connectGen;
    final generation = ++_renderGeneration;
    final source = _source;
    final sourceTime = _sourceTime;
    final started = _renderStarted = _elapsed;
    _renderDirty = false;
    int pending = scalarPixels == null ? 1 : 2;

    Future<void> decode(Uint32List input, {bool scalar = false}) async {
      final ui.Image next;
      try {
        next = await decodePixels(input.buffer.asUint8List(), w, h);
      } catch (error) {
        if (generation == _renderGeneration) {
          _invalidateRender();
          debugPrint('[probe] render decode failed: $error');
        }
        return;
      }
      if (generation != _renderGeneration) {
        next.dispose();
        return;
      }
      if (!_isCurrent(connection) ||
          !streaming ||
          _elapsed - started >= _stallTimeout) {
        next.dispose();
        _invalidateRender();
        return;
      }
      if (scalar) {
        _pendingScalar = next;
      } else {
        _pendingRgba = next;
      }
      if (--pending > 0) return;
      _renderStarted = null;
      if (_renderDirty || activePalette != renderPalette) {
        _invalidateRender();
        _reRenderCurrent();
        return;
      }
      final firstImage = image == null;
      image?.dispose();
      image = _pendingRgba;
      scalarImage?.dispose();
      scalarImage = _pendingScalar;
      _pendingRgba = _pendingScalar = null;
      // Palette-only redraws must never make an old sensor frame look live.
      final fresh =
          source > _publishedSource &&
          sourceTime != null &&
          _elapsed - sourceTime < _stallTimeout;
      final resumed = fresh && streamStalled;
      if (fresh) {
        _heldColdFrame = false;
        _publishedSource = source;
        _published = _elapsed;
        lastPublishedAt = _now();
        streamStalled = false;
        if (resumed && !busy) status = calibrationError ?? 'Streaming';
      }
      frameTick.value++;
      if (firstImage || resumed) notifyListeners();
    }

    unawaited(decode(pixels));
    if (scalarPixels != null) unawaited(decode(scalarPixels, scalar: true));
  }

  // ---------------------------------------------------------------------
  // Export
  // ---------------------------------------------------------------------

  static const _storage = MethodChannel('t2s_thermal/storage');
  static const _snapshotFolder = 'thermaLab_Bird';

  String _snapshotStamp() =>
      DateTime.now().toIso8601String().replaceAll(':', '-');

  Future<List<({String filename, String mimeType, Uint8List bytes})>>
  _buildSnapshotEntries(String stamp) async {
    final T2sFrame? f = frame;
    final entries = <({String filename, String mimeType, Uint8List bytes})>[];
    final TemperatureTable? t = table;
    final FrameStats? s = stats;
    final Map<String, Object?> report = <String, Object?>{
      'app': 'thermaLab diagnostics',
      'timestamp': DateTime.now().toIso8601String(),
      'device': device == null
          ? null
          : buildDiagnosticsDeviceMap(
              usbId: usbId(device!.vendorId, device!.productId),
              manufacturer: device!.manufacturerName,
              product: device!.productName,
              usbSerial: device!.serialNumber,
              metadataSerial: f?.meta?.serialNumber,
            ),
      'modes': modes.map((UvcCameraMode m) => m.label).toList(),
      'mode': mode?.label,
      'frame': f == null
          ? null
          : <String, Object?>{
              'width': f.width,
              'imageHeight': f.height,
              'bytes': f.rawBytes.length,
              'fps': fps,
              'framesReceived': framesReceived,
              'undecodableFrames': undecodableFrames,
            },
      'settings': buildDiagnosticsSettingsMap(
        modelSettings: settings,
        shutterCorrection: correction != null,
        deadPixels: correction?.deadPixels.length,
        enhanceMode: enhanceMode,
        enhanceStrength: enhanceStrength,
        ddeStrength: ddeStrength,
        plateauHe: plateauHe,
        shaderLoaded: enhanceProgram != null,
      ),
      'family': family.name,
      'camera': cameraName,
      'metadata': f?.meta?.toJson(),
      'fpaTemp': f?.profile == null ? null : f?.meta?.fpaTemp(f.profile!),
      'coldPreview': coldPreview,
      'coldHeldFrames': _coldHeld,
      'model': coldPreview || f == null || t == null
          ? null
          : <String, Object?>{
              'shutterTempUsed': t.shutterTemp,
              'nanCount': t.nanCount,
              'samples': <String, double>{
                for (int c = 0; c < kTableSize; c += 1024) '$c': t.values[c],
              },
            },
      'stats': f == null || s == null
          ? null
          : <String, Object?>{
              'minCount': s.minCount,
              'maxCount': s.maxCount,
              'meanCount': s.meanCount,
              'stdDev': s.stdDev,
              'centerCount': s.centerCount,
              'centerTemp': s.centerTemp.isFinite ? s.centerTemp : null,
              'centerTempAlt': s.centerTempAlt.isFinite
                  ? s.centerTempAlt
                  : null,
              'minTemp': s.minTemp.isFinite ? s.minTemp : null,
              'maxTemp': s.maxTemp.isFinite ? s.maxTemp : null,
              'point': point == null ? null : <int>[point!.$1, point!.$2],
              'pointTemp': s.pointTemp,
              'pointTempAlt': s.pointTempAlt,
            },
      'log': logLines,
    };
    entries.add((
      filename: 't2s_report_$stamp.json',
      mimeType: 'application/json',
      bytes: utf8.encode(const JsonEncoder.withIndent('  ').convert(report)),
    ));
    if (f == null) return entries;
    entries.add((
      filename: 't2s_frame_$stamp.bin',
      mimeType: 'application/octet-stream',
      bytes: f.rawBytes,
    ));
    final reference = correction?.reference;
    if (reference != null) {
      entries.add((
        filename: 't2s_shutter_reference_$stamp.f32',
        mimeType: 'application/octet-stream',
        bytes: reference.buffer.asUint8List(
          reference.offsetInBytes,
          reference.lengthInBytes,
        ),
      ));
    }
    final png = await image?.toByteData(format: ui.ImageByteFormat.png);
    if (png != null) {
      entries.add((
        filename: 't2s_image_$stamp.png',
        mimeType: 'image/png',
        bytes: png.buffer.asUint8List(png.offsetInBytes, png.lengthInBytes),
      ));
    }
    return entries;
  }

  Future<String> saveSnapshotLocally() async {
    try {
      final entries = await _buildSnapshotEntries(_snapshotStamp());
      String? folder;
      for (final entry in entries) {
        folder = await _storage.invokeMethod<String>('saveToDownloads', {
          'filename': entry.filename,
          'mimeType': entry.mimeType,
          'bytes': entry.bytes,
          'subfolder': _snapshotFolder,
        });
      }
      final result =
          'Saved ${entries.length} files to ${folder ?? 'Downloads/$_snapshotFolder'}';
      log(result);
      return result;
    } catch (e) {
      final result = 'Save failed: $e';
      log(result);
      return result;
    }
  }

  Future<String?> exportSnapshot() async {
    try {
      final stamp = _snapshotStamp();
      final entries = await _buildSnapshotEntries(stamp);
      final dir = await getTemporaryDirectory();
      final files = <XFile>[];
      for (final entry in entries) {
        final file = File('${dir.path}/${entry.filename}');
        await file.writeAsBytes(entry.bytes);
        files.add(XFile(file.path, mimeType: entry.mimeType));
      }
      final result = await _share.share(
        ShareParams(
          files: files,
          text: 'thermaLab diagnostics snapshot $stamp',
        ),
      );
      if (result.status == ShareResultStatus.dismissed) return null;
      final message = 'Exported ${files.length} files';
      log(message);
      return message;
    } catch (e) {
      final result = 'Export failed: $e';
      log(result);
      return result;
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _resumeCalibration?.complete();
    _resumeCalibration = null;
    _bgReleaseTimer?.cancel();
    rawCapture.dispose();
    _usbRetry?.cancel();
    _connectGen++;
    _shutterHoldToken = 0;
    busy = false;
    _lutLoadGen++;
    if (_listeningForOrientation) unawaited(_cancelOrientation());
    appThemeTick.dispose();
    overlayTick.dispose();
    frameTick.dispose();
    _pollTimer?.cancel();
    _invalidateRender();
    _deviceEventsSub?.cancel();
    _streamErrorSub?.cancel();
    image?.dispose();
    image = null;
    scalarImage?.dispose();
    scalarImage = null;
    _pollTimer = null;
    final closing = _teardownHardware();
    if (_ownsCamera) {
      unawaited(
        closing.then((_) => _camera.dispose()).catchError((Object error) {
          debugPrint('USB cleanup failed: $error');
        }),
      );
    }
    super.dispose();
  }
}

/// A user measurement point, in sensor coordinates.
class MeasurePoint {
  MeasurePoint(this.id, this.x, this.y);

  final int id;
  int x;
  int y;
}
