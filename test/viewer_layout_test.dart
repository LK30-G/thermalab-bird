import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data' show Endian;
import 'dart:ui' as ui;

// The viewer still uses the SDK Material widgets.
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:material_symbols_icons/symbols.dart';
import 'package:flutter/gestures.dart' show kLongPressTimeout;
import 'package:flutter/services.dart';
import 'package:flutter/rendering.dart' show MatrixUtils, RenderParagraph;
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_ffi_uvc/flutter_ffi_uvc.dart';
// The path provider plugin exposes platform substitution through this interface.
// ignore: depend_on_referenced_packages
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
// ignore: depend_on_referenced_packages
import 'package:share_plus_platform_interface/share_plus_platform_interface.dart';
import 'package:share_plus/share_plus.dart' show SharePlus;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:t2s_thermal/app/app_strings.dart';
import 'package:t2s_thermal/app/edit_panel.dart';
import 'package:t2s_thermal/app/night_ui.dart';
import 'package:t2s_thermal/app/quick_actions.dart';
import 'package:t2s_thermal/app/rear_probe.dart';
import 'package:t2s_thermal/app/scene_builder.dart';
import 'package:t2s_thermal/app/theme_color.dart';
import 'package:t2s_thermal/app/viewer_page.dart';
import 'package:t2s_thermal/capture/capture_service.dart';
import 'package:t2s_thermal/capture/csv_logger.dart';
import 'package:t2s_thermal/capture/raw_capture.dart';
import 'package:t2s_thermal/overlay/overlay_engine.dart';
import 'package:t2s_thermal/overlay/visible_camera.dart';
import 'package:t2s_thermal/probe/probe_controller.dart';
import 'package:t2s_thermal/probe/probe_page.dart';
import 'package:t2s_thermal/render/palette.dart';
import 'package:t2s_thermal/render/scene_painter.dart';
import 'package:t2s_thermal/render/scene_layout.dart';
import 'package:t2s_thermal/render/thermal_enhance.dart';
import 'package:t2s_thermal/t2s/t2s_frame.dart';

import 't2s_fixture.dart';

class _TestUvcCamera implements UvcCamera {
  @override
  Stream<UvcDeviceEvent> get deviceEvents => const Stream.empty();

  @override
  Stream<UvcStreamError> get streamErrors => const Stream.empty();

  @override
  bool get isPreviewing => false;

  @override
  int? get openedDeviceId => null;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _PollingCamera extends _TestUvcCamera {
  static const device = UvcUsbDevice(
    deviceId: 1,
    deviceName: 'test',
    vendorId: 0x0bda,
    productId: 0x5830,
    productName: 'test',
    manufacturerName: '',
    serialNumber: '',
    hasPermission: true,
  );
  static const mode = UvcCameraMode(
    frameFormat: 3,
    formatName: 'YUYV',
    width: 256,
    height: 384,
    fps: 25,
  );

  UvcRawFrame? next;
  bool _previewing = false;

  @override
  bool get isPreviewing => _previewing;

  @override
  Future<bool> ensureCameraPermission() async => true;

  @override
  Future<void> openUsbDevice(int deviceId) async {}
  @override
  Future<void> closeUsbDevice() async {}

  @override
  List<UvcCameraMode> supportedModes() => [mode];

  @override
  Future<UvcPreviewStartResult> startPreview(
    UvcCameraMode mode, {
    UvcPreviewPolicy policy = UvcPreviewPolicy.stableFrames,
    int consecutiveValidFrames = 3,
    Duration timeout = const Duration(seconds: 2),
  }) async {
    _previewing = true;
    return UvcPreviewStartResult(
      mode: mode,
      success: true,
      validFrameCount: 1,
      consecutiveValidFrames: 1,
      errorCount: 0,
      elapsed: Duration.zero,
    );
  }

  @override
  UvcRawFrame? copyLatestRawFrame() => next;

  @override
  Uint8List controlTransfer({
    required int requestType,
    required int request,
    required int value,
    required int index,
    Uint8List? data,
    int length = 0,
    int timeoutMs = 1000,
  }) => Uint8List(length);

  @override
  Future<void> stopPreview() async => _previewing = false;
}

class _InactiveVisibleCamera extends VisibleCamera {
  @override
  Future<void> stop() async {}
}

class _StreamingController extends ProbeController {
  _StreamingController({super.rawCapture}) : super(camera: _TestUvcCamera()) {
    final recorder = ui.PictureRecorder();
    ui.Canvas(recorder).drawColor(Colors.black, ui.BlendMode.src);
    final picture = recorder.endRecording();
    image = picture.toImageSync(256, 192);
    picture.dispose();
    quarterTurns = 0;
    frame = T2sFrame.decode(buildFrame(), 256, 196);
    stats = const FrameStats(
      minCount: 9000,
      maxCount: 9000,
      meanCount: 9000,
      stdDev: 0,
      centerCount: 9000,
      minTemp: 20,
      maxTemp: 20,
      centerTemp: 20,
      centerTempAlt: 20,
      pointTempAlt: null,
      pointCount: null,
      pointTemp: null,
      hottest: (0, 0),
      coldest: (0, 0),
      nanCount: 0,
      scaleLow: 15,
      scaleHigh: 25,
    );
  }

  @override
  bool streaming = true;

  int retries = 0;
  int reconnects = 0;

  @override
  Future<void> retryCalibration() async => retries++;

  @override
  Future<void> reconnect() async => reconnects++;

  @override
  bool calibrationPending = false;

  @override
  double focusRatio = 0;

  @override
  double focusPeak = 0;

  @override
  void resetFocusPeak() {
    focusPeak = 0;
    focusRatio = 0;
    super.resetFocusPeak();
  }

  @override
  Future<bool> ensureCameraPermission() async => true;

  int shutterCalls = 0;

  @override
  Future<void> runShutterCorrection() async => shutterCalls++;

  void setStreamState({required bool connected, bool calibrating = false}) {
    streaming = connected;
    calibrationPending = calibrating;
    notifyListeners();
  }
}

class _ToggleCsv extends CsvLogger {
  _ToggleCsv(super.controller);
  @override
  bool recording = false;
  void change(bool active) {
    recording = active;
    notifyListeners();
  }
}

class _LiveCaptureService extends CaptureService {
  _LiveCaptureService(super.controller, super.csv, super.camera);

  @override
  bool get streaming => true;
}

class _TimerCapture extends CaptureService {
  _TimerCapture(super.controller, super.csv, super.camera);
  @override
  bool recording = false;
  @override
  Duration get recordingDuration => const Duration(seconds: 5);
}

class _TestPathProvider extends PathProviderPlatform {
  _TestPathProvider(this.directory);
  final Directory directory;

  @override
  Future<String?> getTemporaryPath() async => directory.path;
}

class _TestShare extends SharePlatform {
  late Completer<ShareParams> reports;

  @override
  Future<ShareResult> share(ShareParams params) async {
    reports.complete(params);
    return const ShareResult('test-target', ShareResultStatus.success);
  }
}

Rect _paintRect(WidgetTester tester, Finder finder) {
  final box = tester.renderObject<RenderBox>(finder);
  return MatrixUtils.transformRect(
    box.getTransformTo(null),
    Offset.zero & box.size,
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets(
    'RAW shortcut taps once, holds to record, tap stops and idle background pauses',
    (tester) async {
      SharedPreferences.setMockInitialValues({'shadingHintShown': true});
      var storage = Completer<Directory>();
      final raw = RawCapture(directory: () => storage.future);
      final c = _StreamingController(rawCapture: raw)
        ..quickActions = [QuickAction.rawCapture];
      final csv = _ToggleCsv(c);
      final camera = _InactiveVisibleCamera();
      final capture = CaptureService(c, csv, camera);
      final overlay = OverlayEngine(c, camera);
      addTearDown(() {
        overlay.dispose();
        capture.dispose();
        csv.dispose();
        camera.dispose();
        c.dispose();
      });
      await tester.pumpWidget(
        MaterialApp(
          home: ViewerPage(controller: c, capture: capture, overlay: overlay),
        ),
      );
      await tester.pumpAndSettle();
      final key = find.byKey(const ValueKey(QuickAction.rawCapture));
      await tester.tap(key);
      expect(raw.accepting, isTrue);
      expect(raw.recording, isFalse);
      storage.completeError(FileSystemException('offline'));
      await tester.pumpAndSettle();
      storage = Completer<Directory>();
      await tester.longPress(key);
      await tester.pump();
      expect(find.text('■ RAW'), findsOneWidget);
      expect(raw.recording, isTrue);
      expect(capture.needsThermalFrames, isTrue);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      expect(c.pollingPaused, isFalse);
      csv.change(true);
      await tester.tap(key);
      expect(raw.recording, isFalse);
      expect(c.pollingPaused, isFalse);
      csv.change(false);
      expect(c.pollingPaused, isTrue);
      c.streaming = false;
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      c.setUsbForeground(false);
      storage.completeError(FileSystemException('offline'));
      await tester.pumpAndSettle();
      expect(c.pollingPaused, isFalse);
    },
  );

  testWidgets(
    'S21 four-way painted borders, menu geometry and recording timer',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(384, 853);
      tester.view.padding = const FakeViewPadding(top: 28, bottom: 23);
      addTearDown(tester.view.resetPadding);
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      SharedPreferences.setMockInitialValues({'shadingHintShown': true});
      final c = _StreamingController()
        ..quarterTurns = 1
        ..fps = 25;
      final csv = CsvLogger(c);
      final camera = _InactiveVisibleCamera();
      final capture = _TimerCapture(c, csv, camera);
      final overlay = OverlayEngine(c, camera);
      addTearDown(() {
        overlay.dispose();
        capture.dispose();
        csv.dispose();
        camera.dispose();
        c.dispose();
      });
      await tester.pumpWidget(
        MaterialApp(
          theme: birdTheme(nightUi: false),
          home: ViewerPage(controller: c, capture: capture, overlay: overlay),
        ),
      );
      const safe = Rect.fromLTRB(0, 28, 384, 830);
      Finder key<T>(T value) => find.byKey(ValueKey<T>(value));
      Rect rect(Finder f) => _paintRect(tester, f);
      void inside(Rect outer, Rect inner) {
        final limit = outer.inflate(.001);
        expect(
          limit.expandToInclude(inner),
          limit,
          reason: '$inner must fit inside $outer',
        );
      }

      final scene = key('thermal-image');
      final bar = key('quick-actions');
      final menu = key('action-menu');
      await c.setFocusAssistEnabled(true);
      // Exercise a non-central anchor in both toolbar directions.
      await c.setQuickActions([
        QuickAction.palette,
        QuickAction.plateauHe,
        QuickAction.enhanceMode,
        QuickAction.crosshair,
        QuickAction.highlight,
      ]);
      for (var turns = 0; turns < 4; turns++) {
        capture.recording = false;
        c.deviceUiTurns = turns;
        c.notifyListeners();
        await tester.pumpAndSettle();
        final frame = rect(scene);
        expect(frame.size, const Size(384, 512));
        final top = rect(key('top-bar'));
        inside(top, rect(key(turns.isOdd ? 'landscape-hud' : 'portrait-hud')));
        inside(top, rect(key('fps-badge')));
        inside(top, rect(find.byTooltip('Arrange display')));
        final slot = rect(key('mode-slot'));
        final modes = key('mode-switch');
        inside(slot, rect(modes));
        for (final label in ['PHOTO', 'VIDEO']) {
          inside(rect(modes), rect(find.text(label)));
        }
        inside(safe, rect(key('primary-toolbar-action')));
        for (final action in QuickAction.defaults) {
          final tile = key(action);
          final border = find
              .descendant(of: tile, matching: find.byType(AnimatedContainer))
              .first;
          inside(rect(bar), rect(border).inflate(6));
          expect(rect(border).overlaps(frame), isFalse);
          if (![
            QuickAction.palette,
            QuickAction.plateauHe,
            QuickAction.crosshair,
            QuickAction.enhanceMode,
          ].contains(action)) {
            continue;
          }
          await tester.longPress(tile);
          await tester.pumpAndSettle();
          expect(rect(scene), frame);
          inside(rect(bar), rect(border).inflate(6));
          final well =
              tester.widget<AnimatedContainer>(border).decoration!
                  as BoxDecoration;
          expect((well.border! as Border).left.width, 2);
          expect(well.boxShadow, isNotEmpty);
          inside(safe, rect(menu).inflate(11));
          final shape =
              tester.widget<Material>(menu).shape! as RoundedRectangleBorder;
          expect(shape.side.style, BorderStyle.solid);
          final card = rect(menu);
          expect(
            turns == 2
                ? card.top - rect(bar).bottom
                : rect(bar).top - card.bottom,
            closeTo(8, .001),
          );
          expect(
            card.height,
            closeTo(
              action == QuickAction.crosshair
                  ? (turns.isOdd ? 134 : 108)
                  : turns.isOdd
                  ? (action == QuickAction.palette ? 88 : 84)
                  : 58,
              .001,
            ),
          );
          if (action == QuickAction.plateauHe) {
            expect(card.width, lessThan(safe.width / 2));
            expect(card.center.dx, closeTo(rect(tile).center.dx, .001));
          }
          final rails = find.descendant(
            of: menu,
            matching: find.byType(SingleChildScrollView),
          );
          expect(rails, findsNWidgets(action == QuickAction.crosshair ? 2 : 1));
          for (final rail in tester.widgetList<SingleChildScrollView>(rails)) {
            expect(
              rail.scrollDirection,
              turns.isOdd ? Axis.vertical : Axis.horizontal,
            );
          }
          if (action == QuickAction.crosshair) {
            final aim = key('aim-switch');
            expect(tester.getSize(aim), const Size(72, 40));
            expect(tester.widget<Container>(aim).child, isA<Row>());
            final styles = rect(turns == 3 ? rails.first : rails.last);
            final colors = rect(turns == 3 ? rails.last : rails.first);
            inside(styles, rect(aim));
            expect(styles.overlaps(colors), isFalse);
            expect(
              turns == 2 ? styles.bottom : colors.bottom,
              lessThan(turns == 2 ? colors.top : styles.top),
            );
            for (final style in CrosshairStyle.values) {
              inside(styles, rect(key(style)));
            }
            for (final color in CrosshairColor.values) {
              inside(colors, rect(key(color)));
            }
          } else {
            final options = find.descendant(
              of: menu,
              matching: find.byType(AnimatedContainer),
            );
            if (action == QuickAction.palette) {
              expect(options, findsNWidgets(6));
              expect(card.width, closeTo(turns.isOdd ? 318 : 334, .001));
              final swatches = find.descendant(
                of: menu,
                matching: find.byType(PaletteSwatch),
              );
              for (var i = 0; i < 6; i++) {
                expect(tester.getSize(swatches.at(i)).width, 64);
                inside(rect(options.at(i)), rect(swatches.at(i)));
              }
            }
            if (action == QuickAction.plateauHe) {
              expect(options, findsNWidgets(2));
            }
            for (var i = 0; i < options.evaluate().length; i++) {
              final option = options.at(i);
              if (action == QuickAction.palette) {
                expect(tester.getSize(option), const Size(76, 46));
                if (turns.isOdd) inside(rect(rails.first), rect(option));
              }
              await tester.ensureVisible(option);
              await tester.pumpAndSettle();
              inside(rect(rails.first), rect(option));
              inside(rect(menu), rect(option));
            }
            await tester.tap(options.last);
            await tester.pumpAndSettle();
            expect(menu, findsOneWidget);
          }
          await tester.tapAt(frame.center);
          await tester.pumpAndSettle();
          expect(menu, findsNothing);
          expect(rect(scene), frame);
        }
        capture.recording = true;
        capture.notifyListeners();
        await tester.pumpAndSettle();
        inside(slot, rect(find.text('● 00:05')));
        expect(rect(scene), frame);
        expect(tester.takeException(), isNull);
      }
    },
  );

  testWidgets(
    'S21 portrait keeps a 3:4 scene and five shortcuts in the margins',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(384, 853);
      tester.view.padding = const FakeViewPadding(top: 28, bottom: 23);
      addTearDown(tester.view.resetPadding);
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      SharedPreferences.setMockInitialValues({'shadingHintShown': true});
      final c = _StreamingController()
        ..quarterTurns = 1
        ..fps = 25;
      final csv = CsvLogger(c);
      final camera = _InactiveVisibleCamera();
      final capture = CaptureService(c, csv, camera);
      final overlay = OverlayEngine(c, camera);
      addTearDown(() {
        overlay.dispose();
        capture.dispose();
        csv.dispose();
        camera.dispose();
        c.dispose();
      });
      await tester.pumpWidget(
        MaterialApp(
          theme: birdTheme(nightUi: false),
          home: ViewerPage(controller: c, capture: capture, overlay: overlay),
        ),
      );
      for (final turns in [0, 2]) {
        c.deviceUiTurns = turns;
        c.notifyListeners();
        await tester.pumpAndSettle();
        final scene = tester.getRect(
          find.byKey(const ValueKey('thermal-image')),
        );
        expect(scene.size, const Size(384, 512));
        expect(find.text('25Hz'), findsOneWidget);
        final top = tester.getRect(find.byKey(const ValueKey('top-bar')));
        expect(top.height, 80);
        expect(top.overlaps(scene), isFalse);
        for (final action in QuickAction.defaults) {
          final tile = tester.getRect(find.byKey(ValueKey(action)));
          expect(tile.width, closeTo(60, .001));
          expect(tile.height, closeTo(60, .001));
          expect(tile.overlaps(scene), isFalse);
          expect(tile.left, greaterThanOrEqualTo(6));
          expect(tile.right, lessThanOrEqualTo(378));
        }
        expect(
          find.byKey(const ValueKey(QuickAction.rawCapture)),
          findsNothing,
        );
      }
    },
  );

  for (final night in [false, true]) {
    testWidgets('stream recovery actions in all rotations, night=$night', (
      tester,
    ) async {
      SharedPreferences.setMockInitialValues({'shadingHintShown': true});
      final c = _StreamingController()..nightUi = night;
      final csv = CsvLogger(c);
      final camera = _InactiveVisibleCamera();
      final capture = _LiveCaptureService(c, csv, camera);
      final overlay = OverlayEngine(c, camera);
      addTearDown(() {
        overlay.dispose();
        capture.dispose();
        csv.dispose();
        camera.dispose();
        c.dispose();
      });
      await tester.pumpWidget(
        MaterialApp(
          theme: birdTheme(nightUi: night),
          home: ViewerPage(controller: c, capture: capture, overlay: overlay),
        ),
      );
      await tester.pumpAndSettle();
      final image = find.byKey(const ValueKey('thermal-image'));
      for (var turns = 0; turns < 4; turns++) {
        c.deviceUiTurns = turns;
        c.streamStalled = false;
        c.notifyListeners();
        await tester.pumpAndSettle();
        final size = tester.getSize(image);
        c.streamStalled = true;
        c.notifyListeners();
        await tester.pumpAndSettle();
        expect(tester.getSize(image), size);
        expect(
          find.byKey(const ValueKey('stream-stalled-banner')),
          findsOneWidget,
        );
        await tester.tap(find.text('Reconnect'));
        expect(c.reconnects, turns + 1);
        expect(tester.takeException(), isNull);
      }
      c.streamStalled = false;
      c.calibrationError = 'Shutter calibration failed';
      c.notifyListeners();
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('calibration-error-banner')),
        findsOneWidget,
      );
      c.image?.dispose();
      c.image = null;
      c.notifyListeners();
      await tester.pumpAndSettle();
      expect(find.text('Shutter calibration failed'), findsOneWidget);
      expect(find.text('Calibrating camera…'), findsNothing);
      await tester.tap(find.text('Retry'));
      expect(c.retries, 1);
    });
  }

  test(
    'gravity mapping covers every angle, including dead bands and inversion',
    () {
      for (final current in [0, 1, 2, 3]) {
        for (int angle = -1; angle <= 360; angle++) {
          final expected = switch (angle) {
            >= 0 && <= 30 || >= 330 && <= 359 => 0,
            >= 60 && <= 120 => 3,
            >= 150 && <= 210 => 2,
            >= 240 && <= 300 => 1,
            _ => current,
          };
          expect(
            gravityAngleToUiTurns(angle, current),
            expected,
            reason: '$angle degrees from $current',
          );
        }
      }
    },
  );

  test(
    'orientation modes parse safely and request the supported orientations',
    () {
      expect(ScreenOrientationMode.parse(null), ScreenOrientationMode.auto);
      expect(
        ScreenOrientationMode.parse('unknown'),
        ScreenOrientationMode.auto,
      );
      expect(ScreenOrientationMode.parse(1), ScreenOrientationMode.auto);
      for (final mode in ScreenOrientationMode.values) {
        expect(ScreenOrientationMode.parse(mode.name), mode);
      }
      expect(ScreenOrientationMode.auto.orientations, [
        DeviceOrientation.portraitUp,
        DeviceOrientation.portraitDown,
        DeviceOrientation.landscapeLeft,
        DeviceOrientation.landscapeRight,
      ]);
      expect(ScreenOrientationMode.landscape.orientations, [
        DeviceOrientation.landscapeLeft,
        DeviceOrientation.landscapeRight,
      ]);
      expect(ScreenOrientationMode.portrait.orientations, [
        DeviceOrientation.portraitUp,
        DeviceOrientation.portraitDown,
      ]);
    },
  );

  test('orientation locks remember the last turn on each axis', () {
    final controller = _StreamingController();
    addTearDown(controller.dispose);
    controller.orientationMode = ScreenOrientationMode.portrait;
    for (final (turns, expected) in [(1, 0), (2, 2), (3, 2), (1, 2), (0, 0)]) {
      controller.deviceUiTurns = turns;
      expect(controller.effectiveUiTurns, expected);
    }
    controller.orientationMode = ScreenOrientationMode.landscape;
    expect(controller.effectiveUiTurns, 1);
    controller.deviceUiTurns = 3;
    controller.deviceUiTurns = 2;
    expect(controller.effectiveUiTurns, 3);
    controller.orientationMode = ScreenOrientationMode.portrait;
    expect(controller.effectiveUiTurns, 2);
    controller.orientationMode = ScreenOrientationMode.auto;
    expect(controller.effectiveUiTurns, 2);
  });

  test('1.1.0+2 preferences load without overwriting saved values', () async {
    final Map<String, Object> legacy = {
      'palette': 'Rainbow',
      'quarterTurns': 2,
      'mirror': true,
      'enhanceMode': 'v1',
      'flatFieldEnabled': false,
      'viewTurns': 2,
      'plateauHe': true,
      'layout':
          '{"showClock":false,"clockX":0.2,"clockY":0.3,"showCentre":false}',
    };
    SharedPreferences.setMockInitialValues(legacy);
    final requests = <Object?>[];
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'SystemChrome.setPreferredOrientations') {
        requests.add(call.arguments);
      }
      return null;
    });
    addTearDown(
      () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
    );
    final controller = ProbeController(camera: _TestUvcCamera());
    addTearDown(controller.dispose);
    final enhancerReady = Completer<void>();
    controller.addListener(() {
      if (controller.paletteLutImage != null && !enhancerReady.isCompleted) {
        enhancerReady.complete();
      }
    });
    await controller.loadPreferences();
    await enhancerReady.future;
    expect(controller.orientationMode, ScreenOrientationMode.auto);
    expect(controller.appLanguage, AppLanguage.system);
    expect(controller.quickActions, QuickAction.defaults);
    expect(controller.primaryToolbarAction, QuickAction.palette);
    expect(requests, isEmpty);
    expect(controller.plateauHe, isTrue);
    expect(controller.effectiveUiTurns, 0);
    expect(controller.palette, Palette.rainbow);
    expect(controller.quarterTurns, 2);
    expect(controller.mirror, isTrue);
    expect(controller.enhanceMode, EnhanceMode.v1);
    expect(controller.flatFieldEnabled, isFalse);
    expect(controller.layout.showClock, isFalse);
    expect(controller.layout.showCentre, isFalse);
    expect(controller.layout.clockPos, const Offset(.2, .3));
    expect(controller.layout.showCrosshair, isFalse);
    expect(controller.layout.crosshairPos, const Offset(.5, .5));
    final prefs = await SharedPreferences.getInstance();
    expect({for (final key in prefs.getKeys()) key: prefs.get(key)}, legacy);
  });

  test(
    'highlight preferences round trip, clamp and remember the enabled span',
    () async {
      SharedPreferences.setMockInitialValues({'palette': 'Bird dusk'});
      final c = ProbeController(camera: _TestUvcCamera());
      addTearDown(c.dispose);
      await c.loadPreferences();
      final prefs = await SharedPreferences.getInstance();
      expect(c.highlightSpan, 0.0);
      expect(c.activePalette, same(Palette.birdNight));
      expect(prefs.containsKey('highlightSpan'), isFalse);

      await c.toggleHighlight();
      expect(c.highlightSpan, 0.20);
      expect(prefs.getDouble('highlightSpan'), 0.20);
      await c.setHighlightSpan(0.253, persist: false);
      expect(c.highlightSpan, 0.25);
      expect(prefs.getDouble('highlightSpan'), 0.20);
      await c.setHighlightSpan(0.253);
      expect(prefs.getDouble('highlightSpan'), 0.25);
      await c.toggleHighlight();
      expect(c.activePalette, same(Palette.birdNight));
      expect(prefs.getDouble('highlightSpan'), 0.0);
      await c.toggleHighlight();
      expect(c.highlightSpan, 0.25);

      for (final (value, expected) in [
        (0.001, 0.05),
        (1.0, 0.40),
        (-0.2, 0.0),
        (double.nan, 0.0),
        (double.infinity, 0.0),
        (0.316, 0.32),
      ]) {
        await c.applySetting('highlightSpan', value);
        expect(c.highlightSpan, expected);
        expect(c.viewSettings()['highlightSpan'], expected);
        expect(prefs.getDouble('highlightSpan'), expected);
      }

      final restored = ProbeController(camera: _TestUvcCamera());
      addTearDown(restored.dispose);
      final lutReady = Completer<void>();
      restored.addListener(() {
        if (restored.paletteLutImage != null && !lutReady.isCompleted) {
          lutReady.complete();
        }
      });
      await restored.loadPreferences();
      await lutReady.future;
      expect(restored.highlightSpan, 0.32);
      expect(restored.palette, same(Palette.birdNight));
      expect(restored.activePalette.rgba, c.activePalette.rgba);
      expect(restored.paletteLutImage, same(restored.activePalette.lutImage));
      await restored.toggleHighlight();
      await restored.toggleHighlight();
      expect(restored.highlightSpan, 0.32);
    },
  );

  test(
    'cached GPU LUT swaps immediately and obsolete decodes cannot replace it',
    () async {
      SharedPreferences.setMockInitialValues({});
      final c = ProbeController(camera: _TestUvcCamera());
      addTearDown(c.dispose);
      await c.setHighlightSpan(0.20);
      final cached = c.activePalette;
      final cachedImage = cached.lutImage!;
      final spanPending = c.setHighlightSpan(0.35, persist: false);
      final oldSpan = c.activePalette;
      expect(oldSpan.lutImage, isNull);
      expect(c.paletteLutImage, same(cachedImage));
      final palettePending = c.setPalette(Palette.birdAlert);
      final oldPalette = c.activePalette;
      expect(oldPalette.lutImage, isNull);
      expect(c.palette, same(Palette.birdAlert));
      expect(c.paletteLutImage, same(cachedImage));
      final latestSpan = c.setHighlightSpan(0.20);
      final latestPalette = c.setPalette(cached);
      expect(c.palette, same(Palette.iron));
      expect(c.activePalette, same(cached));
      expect(c.paletteLutImage, same(cachedImage));
      await Future.wait([
        spanPending,
        palettePending,
        latestSpan,
        latestPalette,
      ]);
      expect(oldSpan.lutImage, isNotNull);
      expect(oldPalette.lutImage, isNotNull);
      expect(c.paletteLutImage, same(cachedImage));

      final disable = c.setHighlightSpan(0.0);
      final reenable = c.setHighlightSpan(0.20);
      expect(c.paletteLutImage, same(cachedImage));
      await Future.wait([disable, reenable]);
      expect(c.paletteLutImage, same(cachedImage));
    },
  );

  testWidgets(
    'overlay tick updates zoom badge, shortcut and primary action together',
    (tester) async {
      SharedPreferences.setMockInitialValues({'shadingHintShown': true});
      final c = _StreamingController();
      await c.setQuickActions([QuickAction.zoom]);
      await c.setPrimaryToolbarAction(QuickAction.zoom);
      final csv = CsvLogger(c);
      final camera = _InactiveVisibleCamera();
      final capture = CaptureService(c, csv, camera);
      final overlay = OverlayEngine(c, camera);
      addTearDown(() {
        overlay.dispose();
        capture.dispose();
        csv.dispose();
        camera.dispose();
        c.dispose();
      });
      await tester.pumpWidget(
        MaterialApp(
          home: ViewerPage(controller: c, capture: capture, overlay: overlay),
        ),
      );
      await tester.pumpAndSettle();
      final primary = find.byKey(const ValueKey('primary-toolbar-action'));
      final quick = find.byKey(const ValueKey(QuickAction.zoom));
      int pageChanges = 0;
      c.addListener(() => pageChanges++);
      await tester.tap(primary);
      await tester.pumpAndSettle();
      expect(find.text('2x'), findsNWidgets(3));
      await tester.tap(quick);
      await tester.pumpAndSettle();
      expect(find.text('4x'), findsNWidgets(3));
      expect(pageChanges, 0);
    },
  );

  test('zoom shortcut advances intermediate values and wraps near 4x', () {
    final c = ProbeController(camera: _TestUvcCamera());
    addTearDown(c.dispose);
    for (final (input, next) in [
      (0.0, 2.0),
      (1.6, 2.0),
      (2.0, 4.0),
      (2.3, 4.0),
      (3.8, 1.0),
      (5.0, 1.0),
    ]) {
      c.setZoomFactor(input);
      expect(c.zoomFactor, input.clamp(1.0, 4.0));
      c.cycleZoom();
      expect(c.zoomFactor, next);
    }
  });

  test(
    'focus runs only when enabled and publishes through frameTick',
    () async {
      SharedPreferences.setMockInitialValues({});
      final camera = _PollingCamera();
      final c = ProbeController(camera: camera);
      addTearDown(() async {
        await c.disconnect();
        c.dispose();
      });
      await c.connect(_PollingCamera.device);
      expect(c.streaming, isTrue);
      int rebuilds = 0;
      c.addListener(() => rebuilds++);

      final bytes = ByteData(256 * 384 * 2);
      for (int i = 0; i < 256 * 192; i++) {
        bytes.setUint16(
          (256 * 192 + i) * 2,
          i % 256 < 128 ? 18600 : 19300,
          Endian.little,
        );
      }
      Future<void> publish(int sequence) async {
        final ready = Completer<void>();
        void onFrame() => ready.complete();
        c.frameTick.addListener(onFrame);
        try {
          camera.next = UvcRawFrame(
            frameFormat: 3,
            width: 256,
            height: 384,
            bytes: bytes.buffer.asUint8List(),
            sequence: sequence,
          );
          await ready.future.timeout(const Duration(seconds: 3));
        } finally {
          c.frameTick.removeListener(onFrame);
        }
      }

      await c.setFocusAssistEnabled(false);
      await publish(1);
      expect(c.image, isNotNull);
      expect(c.focusScore, 0);
      expect(c.focusPeak, 0);
      await c.setFocusAssistEnabled(true);
      final int before = rebuilds;
      await publish(2);
      expect(c.focusScore, greaterThan(0));
      expect(c.focusRatio, 1);
      expect(rebuilds, before);
      c.setZoomFactor(2);
      expect(c.focusPeak, 0);
      await publish(3);
      expect(c.focusPeak, greaterThan(0));
      c.resetFocusPeak();
      expect(c.focusPeak, 0);
      await c.setFocusAssistEnabled(false);
      final int disabledRebuilds = rebuilds;
      await publish(4);
      expect(c.focusScore, 0);
      expect(c.focusPeak, 0);
      expect(rebuilds, disabledRebuilds);
    },
  );

  test(
    'AE lock captures current temperatures, persists, and returns to auto',
    () async {
      SharedPreferences.setMockInitialValues({});
      final c = ProbeController(camera: _TestUvcCamera());
      addTearDown(c.dispose);
      final prefs = await SharedPreferences.getInstance();
      c.scaleLow = 18.2;
      c.scaleHigh = 34.6;
      await c.toggleScaleLock();
      expect((c.fixedMin, c.fixedMax, c.fixedScale), (18.2, 34.6, true));
      expect(
        (
          prefs.getDouble('fixedMin'),
          prefs.getDouble('fixedMax'),
          prefs.getBool('fixedScale'),
        ),
        (18.2, 34.6, true),
      );
      await c.toggleScaleLock();
      expect(c.fixedScale, isFalse);
      expect(prefs.getBool('fixedScale'), isFalse);
      c.scaleLow = 28;
      c.scaleHigh = 28.2;
      await c.lockCurrentScale();
      expect((c.fixedMin, c.fixedMax, c.fixedScale), (28, 29, true));
    },
  );

  test(
    '1.3.0+4 preferences keep old keys and default new controls safely',
    () async {
      final legacy = <String, Object>{
        'palette': 'Bird dusk',
        'quickActions': ['crosshair', 'fixedScale', 'palette'],
        'fixedScale': true,
        'fixedMin': 10.0,
        'fixedMax': 42.0,
        'layout': '{"crosshairX":0.25,"crosshairY":0.75}',
      };
      SharedPreferences.setMockInitialValues(legacy);
      final c = ProbeController(camera: _TestUvcCamera());
      addTearDown(c.dispose);
      final ready = Completer<void>();
      c.addListener(() {
        if (c.paletteLutImage != null && !ready.isCompleted) ready.complete();
      });
      expect(c.focusAssistEnabled, isTrue);
      await c.loadPreferences();
      await ready.future;
      expect(c.palette, Palette.birdNight);
      expect(c.layout.crosshairPos, const Offset(.25, .75));
      expect(QuickAction.encode(c.quickActions), legacy['quickActions']);
      expect((c.fixedMin, c.fixedMax, c.fixedScale), (10, 42, true));
      expect(
        (c.zoomFactor, c.focusAssistEnabled, c.volumeKeysEnabled, c.nightUi),
        (1, true, true, false),
      );
      final prefs = await SharedPreferences.getInstance();
      expect({for (final key in prefs.getKeys()) key: prefs.get(key)}, legacy);
      await c.applySetting('volumeKeysEnabled', false);
      await c.applySetting('nightUi', true);
      expect(prefs.getBool('volumeKeysEnabled'), isFalse);
      expect(prefs.getBool('nightUi'), isTrue);
      await c.setFocusAssistEnabled(false);
      expect(prefs.getBool('focusAssistEnabled'), isFalse);
      final reopened = ProbeController(camera: _TestUvcCamera());
      addTearDown(reopened.dispose);
      await reopened.loadPreferences();
      expect(reopened.focusAssistEnabled, isFalse);
      expect(reopened.viewSettings()['focusAssistEnabled'], isFalse);
      await reopened.applySetting('focusAssistEnabled', true);
      expect(reopened.focusAssistEnabled, isTrue);
      expect(prefs.getBool('focusAssistEnabled'), isTrue);
    },
  );

  testWidgets('pinch, zoomed touch mapping, pure view and volume key scope', (
    tester,
  ) async {
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    SharedPreferences.setMockInitialValues({'shadingHintShown': true});
    final c = _StreamingController();
    final csv = CsvLogger(c);
    final camera = _InactiveVisibleCamera();
    final capture = CaptureService(c, csv, camera);
    final overlay = OverlayEngine(c, camera);
    final toggles = <bool>[];
    const keys = MethodChannel('t2s_thermal/keys');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (_) async => null,
    );
    messenger.setMockMethodCallHandler(keys, (call) async {
      expect(call.method, 'setVolumeKeysEnabled');
      toggles.add(call.arguments as bool);
      return null;
    });
    addTearDown(() {
      messenger.setMockMethodCallHandler(keys, null);
      messenger.setMockMethodCallHandler(SystemChannels.platform, null);
      overlay.dispose();
      capture.dispose();
      csv.dispose();
      camera.dispose();
      c.dispose();
    });
    Future<void> key(String action) => messenger.handlePlatformMessage(
      keys.name,
      keys.codec.encodeMethodCall(MethodCall(action)),
      (_) {},
    );

    await tester.pumpWidget(
      ListenableBuilder(
        listenable: c,
        child: ViewerPage(controller: c, capture: capture, overlay: overlay),
        builder: (context, child) => MaterialApp(
          theme: birdTheme(
            nightUi: c.nightUi,
            themeColor: AppThemeColor.iceBlue,
          ),
          home: child,
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(toggles, [true]);

    final image = find.byKey(const ValueKey('thermal-image'));
    final quickBar = find.byKey(const ValueKey('quick-actions'));
    final center = tester.getCenter(image);
    final left = await tester.startGesture(
      center - const Offset(30, 0),
      pointer: 1,
    );
    final right = await tester.startGesture(
      center + const Offset(30, 0),
      pointer: 2,
    );
    await left.moveBy(const Offset(-35, 0));
    await right.moveBy(const Offset(35, 0));
    await left.up();
    await right.up();
    await tester.pumpAndSettle();
    expect(c.zoomFactor, closeTo(130 / 60, .1));

    c.setZoomFactor(2);
    await tester.pumpAndSettle();
    final rect = tester.getRect(image);
    await tester.longPressAt(
      Offset(rect.left + rect.width * .25, rect.center.dy),
    );
    expect(c.measurePoints.single.x, 96);
    expect(c.measurePoints.single.y, 96);
    // Start a pinch over the existing point, then move the remaining finger.
    final mark = Offset(rect.left + rect.width * .25, rect.center.dy);
    final grab = await tester.startGesture(mark, pointer: 3);
    final pinch = await tester.startGesture(
      mark + const Offset(50, 0),
      pointer: 4,
    );
    await pinch.moveBy(const Offset(35, 0));
    await pinch.up();
    await grab.moveBy(const Offset(0, 45));
    await grab.up();
    await tester.pumpAndSettle();
    expect((c.measurePoints.single.x, c.measurePoints.single.y), (96, 96));

    c.setZoomFactor(2);
    c.setFocusAssistEnabled(true);
    await tester.pumpAndSettle();
    final reset = find.byWidgetPredicate(
      (w) => w is Tooltip && w.message == 'Reset focus peak',
    );
    expect(reset, findsOneWidget);
    expect(reset.hitTestable(), findsOneWidget);
    final progress = find.byWidgetPredicate(
      (w) => w is LinearProgressIndicator && w.semanticsLabel == 'Focus assist',
    );
    for (final (ratio, color) in const [
      (.69, Colors.deepOrangeAccent),
      (.70, Colors.amber),
      (.75, Colors.amber),
      (.85, Colors.lightGreenAccent),
    ]) {
      c.focusRatio = ratio;
      c.frameTick.value++;
      await tester.pump();
      final bar = tester.widget<LinearProgressIndicator>(progress);
      expect(bar.value, ratio);
      expect(bar.color, color);
    }
    c.focusRatio = 1;
    await tester.tap(reset);
    await tester.pumpAndSettle(const Duration(milliseconds: 350));
    expect(c.focusRatio, 0);
    await tester.tap(reset);
    await tester.pump(const Duration(milliseconds: 60));
    await tester.tap(reset);
    await tester.pumpAndSettle(const Duration(milliseconds: 350));
    expect(capture.pureView, isFalse);
    expect(reset.hitTestable(), findsOneWidget);
    final zoomBadge = find.text('2x');
    expect(zoomBadge, findsOneWidget);
    final layout = c.layout;

    Future<void> doubleTapImage() async {
      await tester.tap(image);
      await tester.pump(const Duration(milliseconds: 60));
      await tester.tap(image);
      await tester.pumpAndSettle();
    }

    await doubleTapImage();
    expect(capture.pureView, isTrue);
    expect(find.text('Double-tap or Back to exit'), findsOneWidget);
    await tester.pump(const Duration(milliseconds: 1500));
    expect(find.text('Double-tap or Back to exit'), findsNothing);
    expect(image, findsOneWidget);
    expect(quickBar, findsNothing);
    expect(find.byTooltip('Arrange display'), findsNothing);
    expect(reset, findsNothing);
    expect(zoomBadge, findsNothing);
    expect(find.text('PHOTO'), findsNothing);
    expect(c.layout, same(layout));
    c.lastPublishedAt = DateTime(2026, 12, 28, 16, 24, 5);
    c.streamStalled = true;
    c.notifyListeners();
    await tester.pumpAndSettle();
    expect(find.textContaining('Last update 16:24:05'), findsOneWidget);
    await tester.tap(find.text('Reconnect'));
    expect(c.reconnects, 1);
    c.streamStalled = false;
    c.notifyListeners();
    await tester.pumpAndSettle();
    await doubleTapImage();
    expect(capture.pureView, isFalse);
    await doubleTapImage();
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(capture.pureView, isFalse);
    expect(quickBar, findsOneWidget);

    await key('volume_up');
    await tester.pumpAndSettle();
    expect(c.zoomFactor, 4);
    await key('volume_up');
    expect(c.zoomFactor, 1);
    await key('volume_down');
    expect(c.shutterCalls, 1);
    c.busy = true;
    await key('volume_down');
    expect(c.shutterCalls, 1);
    c.busy = false;
    c.family = CameraFamily.tiny1c;
    await key('volume_down');
    expect(c.shutterCalls, 1);

    await tester.tap(find.byTooltip('Arrange display'));
    await tester.pumpAndSettle();
    expect(toggles.last, isFalse);
    await key('volume_up');
    expect(c.zoomFactor, 1);
    final nextClock = !c.layout.showClock;
    await c.setLayout(c.layout.copyWith(showClock: nextClock), persist: false);
    await tester.pump();
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.byType(EditPanel), findsNothing);
    expect(image, findsOneWidget);
    final saved = await SharedPreferences.getInstance();
    expect(jsonDecode(saved.getString('layout')!)['showClock'], nextClock);
    await tester.tap(find.byTooltip('Arrange display'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Done'));
    await tester.pumpAndSettle();
    expect(toggles.last, isTrue);

    await tester.tap(find.text('Settings'));
    await tester.pumpAndSettle();
    expect(toggles.last, isFalse);
    await tester.scrollUntilVisible(find.text('Night vision UI'), 100);
    await tester.tap(find.text('Night vision UI'));
    await tester.pumpAndSettle();
    expect(c.nightUi, isTrue);
    expect(
      Theme.of(
        tester.element(find.text('Night vision UI')),
      ).colorScheme.primary,
      const Color(0xFFD32F2F),
    );
    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(toggles.last, isTrue);
    expect(Theme.of(tester.element(image)).colorScheme.surface, Colors.black);

    c.setZoomFactor(2);
    await tester.pumpAndSettle();
    for (final (ratio, color) in const [
      (.69, Color(0xFF7F1D1D)),
      (.70, Color(0xFFB71C1C)),
      (.75, Color(0xFFB71C1C)),
      (.85, Color(0xFFD32F2F)),
    ]) {
      c.focusRatio = ratio;
      c.frameTick.value++;
      await tester.pump();
      final bar = tester.widget<LinearProgressIndicator>(progress);
      expect(bar.value, ratio);
      expect(bar.color, color);
      expect(bar.backgroundColor, const Color(0xFF4A1010));
    }
    expect(
      tester
          .widget<Icon>(
            find.descendant(
              of: reset,
              matching: find.byIcon(Symbols.restart_alt_rounded),
            ),
          )
          .color,
      instrumentNightInk,
    );
    expect(
      find.byWidgetPredicate(
        (w) =>
            w is DecoratedBox &&
            w.decoration is BoxDecoration &&
            (w.decoration as BoxDecoration).color == instrumentNightInk &&
            (w.decoration as BoxDecoration).boxShadow != null,
      ),
      findsOneWidget,
    );
    expect(
      tester.widget<Text>(zoomBadge).style?.color,
      const Color(0xFFD32F2F),
    );
    expect(
      find.ancestor(
        of: zoomBadge,
        matching: find.byWidgetPredicate(
          (w) =>
              w is Container &&
              w.decoration is BoxDecoration &&
              (w.decoration as BoxDecoration).color == const Color(0xFF4A1010),
        ),
      ),
      findsOneWidget,
    );

    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    await tester.pump();
    expect(toggles.last, isFalse);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump();
    expect(toggles.last, isTrue);
    await c.applySetting('volumeKeysEnabled', false);
    await tester.pumpAndSettle();
    expect(toggles.last, isFalse);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  test(
    'landscape export retains the scale pixels suppressed in preview',
    () async {
      const size = Size(320, 240);
      final c = _StreamingController();
      addTearDown(c.dispose);
      await c.setLayout(
        const SceneLayout(showClock: false, showCrosshair: false),
        persist: false,
      );

      Future<ByteData> pixels(SceneData scene) async {
        final image = await renderScene(scene, size);
        try {
          return (await image.toByteData())!;
        } finally {
          image.dispose();
        }
      }

      for (final turns in [1, 3]) {
        c.deviceUiTurns = turns;
        final exported = buildScene(c)!;
        final preview = buildScene(c, suppressScale: true)!;
        final editing = buildScene(c, suppressScale: true, editing: true)!;
        expect(exported.suppressScale, isFalse);
        expect(preview.withImage(preview.image).suppressScale, isTrue);
        final plate = scaleRect(size, exported);
        expect(scaleRect(size, preview), plate);

        final exportPixels = await pixels(exported);
        final previewPixels = await pixels(preview);
        final editPixels = await pixels(editing);
        expect(
          editPixels.buffer.asUint8List(),
          previewPixels.buffer.asUint8List(),
        );
        final plateWithAntialiasing = plate.inflate(1);
        var changedInPlate = 0;
        var changedOutside = 0;
        for (var y = 0; y < size.height; y++) {
          for (var x = 0; x < size.width; x++) {
            final offset = (y * size.width.toInt() + x) * 4;
            if (exportPixels.getUint32(offset) ==
                previewPixels.getUint32(offset)) {
              continue;
            }
            if (plateWithAntialiasing.contains(Offset(x + .5, y + .5))) {
              changedInPlate++;
            } else {
              changedOutside++;
            }
          }
        }
        expect(changedInPlate, greaterThan(0));
        expect(changedOutside, 0);
      }
    },
  );

  test('UI rotation leaves rendered thermal pixels fixed', () async {
    const size = Size(160, 120);
    final recorder = ui.PictureRecorder();
    final canvas = Canvas(recorder);
    canvas.drawColor(Colors.blue, BlendMode.src);
    canvas.drawRect(
      const Rect.fromLTWH(0, 0, 50, 30),
      Paint()..color = Colors.orange,
    );
    final picture = recorder.endRecording();
    final image = picture.toImageSync(160, 120);
    picture.dispose();
    addTearDown(image.dispose);
    SceneData scene(int turns, {bool labels = false}) => SceneData(
      image: image,
      sensorWidth: 160,
      sensorHeight: 120,
      quarterTurns: 2,
      palette: Palette.iron,
      scaleLow: 15,
      scaleHigh: 25,
      markers: [],
      timestamp: DateTime(2026, 12, 9),
      uiTurns: turns,
      layout: SceneLayout(
        showCrosshair: false,
        showClock: labels,
        showScale: labels,
      ),
    );
    Future<Uint8List> pixels(SceneData data) async {
      final rendered = await renderScene(data, size);
      try {
        return (await rendered.toByteData())!.buffer.asUint8List();
      } finally {
        rendered.dispose();
      }
    }

    final original = await pixels(scene(0));
    final uprightLabels = await pixels(scene(0, labels: true));
    final uprightClock = clockRect(size, scene(0));
    final uprightScale = scaleRect(size, scene(0));
    final canvasBounds = Offset.zero & size;
    final scaleMargin = 6 * size.shortestSide / 360;
    for (final turns in [0, 1, 2, 3]) {
      expect(await pixels(scene(turns)), original);
      final rotated = scene(turns, labels: true);
      if (turns != 0) expect(await pixels(rotated), isNot(uprightLabels));
      final clock = clockRect(size, rotated);
      final scale = scaleRect(size, rotated);
      for (final (plate, upright) in [
        (clock, uprightClock),
        (scale, uprightScale),
      ]) {
        expect(
          plate.width,
          closeTo(turns.isOdd ? upright.height : upright.width, .001),
        );
        expect(
          plate.height,
          closeTo(turns.isOdd ? upright.width : upright.height, .001),
        );
        expect(plate.intersect(canvasBounds), plate);
      }
      final (
        scaleEdge,
        expectedEdge,
        scaleMidpoint,
        expectedMidpoint,
      ) = switch (turns) {
        0 => (
          scale.right,
          size.width - scaleMargin,
          scale.center.dy,
          size.height / 2,
        ),
        1 => (
          scale.bottom,
          size.height - scaleMargin,
          scale.center.dx,
          size.width / 2,
        ),
        2 => (scale.left, scaleMargin, scale.center.dy, size.height / 2),
        _ => (scale.top, scaleMargin, scale.center.dx, size.width / 2),
      };
      expect(
        scaleEdge,
        closeTo(expectedEdge, .001),
        reason: 'scale turn $turns',
      );
      expect(scaleMidpoint, closeTo(expectedMidpoint, .001));

      final (corner, expectedCorner) = switch (turns) {
        0 => (
          clock.bottomLeft,
          canvasBounds.deflate(clockInset(size)).bottomLeft,
        ),
        1 => (clock.topLeft, canvasBounds.deflate(clockInset(size)).topLeft),
        2 => (clock.topRight, canvasBounds.deflate(clockInset(size)).topRight),
        _ => (
          clock.bottomRight,
          canvasBounds.deflate(clockInset(size)).bottomRight,
        ),
      };
      expect(
        (corner - expectedCorner).distance,
        lessThanOrEqualTo(.001),
        reason: 'clock turn $turns',
      );
    }
  });

  testWidgets('offline diagnostics save and share a complete report', (
    tester,
  ) async {
    final directory = Directory.systemTemp.createTempSync(
      'thermalab-diagnostics-',
    );
    final previousPaths = PathProviderPlatform.instance;
    final share = _TestShare();
    PathProviderPlatform.instance = _TestPathProvider(directory);
    final controller = ProbeController(
      camera: _TestUvcCamera(),
      share: SharePlus.custom(share),
    )..log('Offline test log');
    const storage = MethodChannel('t2s_thermal/storage');
    final messenger = tester.binding.defaultBinaryMessenger;
    Map<String, dynamic>? saved;
    Map<String, dynamic>? shared;
    final saveResult = Completer<String>();
    var saves = 0;
    Map<String, dynamic> reportFrom(List<int> bytes) =>
        jsonDecode(utf8.decode(bytes)) as Map<String, dynamic>;
    messenger.setMockMethodCallHandler(storage, (call) async {
      expect(call.method, 'saveToDownloads');
      expect(call.arguments['filename'], matches(r'^t2s_report_.+\.json$'));
      expect(call.arguments['mimeType'], 'application/json');
      expect(call.arguments['subfolder'], 'thermaLab_Bird');
      saved = reportFrom(call.arguments['bytes'] as Uint8List);
      saves++;
      return saveResult.future;
    });
    addTearDown(() {
      messenger.setMockMethodCallHandler(storage, null);
      PathProviderPlatform.instance = previousPaths;
      directory.deleteSync(recursive: true);
      controller.dispose();
    });
    await tester.pumpWidget(
      MaterialApp(home: ProbePage(controller: controller)),
    );
    Finder exportButton(String tooltip) =>
        find.byWidgetPredicate((w) => w is IconButton && w.tooltip == tooltip);
    final saveButton = exportButton('Save locally');
    final shareButton = exportButton('Export snapshot');
    await tester.tap(saveButton);
    await tester.tap(saveButton);
    await tester.tap(shareButton);
    await tester.pump();
    expect(saves, 1);
    expect(tester.widget<IconButton>(saveButton).onPressed, isNull);
    expect(tester.widget<IconButton>(shareButton).onPressed, isNull);
    saveResult.complete('Downloads/thermaLab_Bird');
    await tester.pumpAndSettle();
    expect(tester.widget<IconButton>(shareButton).onPressed, isNotNull);
    expect(
      find.text('Saved 1 files to Downloads/thermaLab_Bird'),
      findsOneWidget,
    );
    await tester.runAsync(() async {
      share.reports = Completer<ShareParams>();
      await tester.tap(find.byTooltip('Export snapshot'));
      final params = await share.reports.future.timeout(
        const Duration(seconds: 5),
      );
      final file = params.files!.single;
      expect(file.mimeType, 'application/json');
      shared = reportFrom(File(file.path).readAsBytesSync());
    });
    await tester.pumpAndSettle();
    for (final report in [saved!, shared!]) {
      for (final field in ['frame', 'metadata', 'fpaTemp', 'model', 'stats']) {
        expect(report, containsPair(field, null));
      }
      for (final field in [
        'app',
        'timestamp',
        'device',
        'modes',
        'mode',
        'settings',
        'family',
        'camera',
        'log',
      ]) {
        expect(report, contains(field));
      }
      expect(report['log'], contains(contains('Offline test log')));
    }
  });

  for (final size in const [
    Size(320, 640),
    Size(320, 740),
    Size(412, 915),
    Size(486, 1080),
  ]) {
    for (final locale in const [Locale('en'), Locale('zh')]) {
      testWidgets(
        'margin layout fits ${size.width}×${size.height} ${locale.languageCode}',
        (tester) async {
          tester.view.devicePixelRatio = 1;
          tester.view.physicalSize = size;
          addTearDown(tester.view.resetPhysicalSize);
          addTearDown(tester.view.resetDevicePixelRatio);
          SharedPreferences.setMockInitialValues({'shadingHintShown': true});
          final c = _StreamingController();
          final csv = CsvLogger(c);
          final camera = _InactiveVisibleCamera();
          final capture = _LiveCaptureService(c, csv, camera);
          final overlay = OverlayEngine(c, camera);
          addTearDown(() {
            overlay.dispose();
            capture.dispose();
            csv.dispose();
            camera.dispose();
            c.dispose();
          });
          if (size.height == 740) await csv.setEnabled(true);
          await c.setQuickActions(QuickAction.values);
          c.setZoomFactor(2);
          c.busy = true;
          c.status = 'Shutter correction…';
          c.nightUi = locale.languageCode == 'zh';
          await tester.pumpWidget(
            MaterialApp(
              locale: locale,
              supportedLocales: const [Locale('en'), Locale('zh')],
              // ignore: deprecated_member_use
              localizationsDelegates: GlobalMaterialLocalizations.delegates,
              theme: birdTheme(nightUi: c.nightUi),
              home: ViewerPage(
                controller: c,
                capture: capture,
                overlay: overlay,
              ),
            ),
          );
          await tester.pumpAndSettle();
          final strings = AppStrings.forLocale(locale);
          final image = find.byKey(const ValueKey('thermal-image'));
          final quick = find.byKey(const ValueKey('quick-actions'));
          final edit = find.byTooltip(strings.text('Arrange display'));
          final reset = find.byTooltip(strings.text('Reset focus peak'));
          final progress = find.byWidgetPredicate(
            (w) =>
                w is LinearProgressIndicator &&
                w.semanticsLabel == strings.text('Focus assist'),
          );
          final margin = find.byKey(const ValueKey('margin-scale-bar'));
          final focus = find.byKey(const ValueKey('focus-bar'));
          final top = find.byKey(const ValueKey('top-bar'));
          final painter = find.byWidgetPredicate(
            (w) => w is CustomPaint && w.painter is ScenePainter,
          );
          SceneData data() =>
              (tester.widget<CustomPaint>(painter).painter as ScenePainter)
                  .data;
          final primary = find.byKey(const ValueKey('primary-toolbar-action'));
          final hud = find.byKey(const ValueKey('landscape-hud'));
          final scaleTrack = find.byKey(
            const ValueKey('hud-temperature-track'),
          );
          if (strings.isZh && size.height == 640) {
            await c.setQuickActions(QuickAction.values.take(5));
            await tester.pumpAndSettle();
            await tester.longPress(
              find.byKey(const ValueKey(QuickAction.enhanceMode)),
            );
            await tester.pumpAndSettle();
            final menu = find.byKey(const ValueKey('action-menu'));
            final original = find.descendant(
              of: menu,
              matching: find.text('原图'),
            );
            await tester.ensureVisible(original);
            await tester.pumpAndSettle();
            await tester.tap(original);
            await tester.pumpAndSettle();
            expect(c.enhanceMode, EnhanceMode.off);
            expect(menu, findsOneWidget);
            final bird = find.descendant(of: menu, matching: find.text('观鸟超分'));
            await tester.tap(bird);
            await tester.pumpAndSettle();
            expect(c.enhanceMode, EnhanceMode.bird);
            expect(menu, findsOneWidget);
            await tester.tapAt(const Offset(2, 2));
            await tester.pumpAndSettle();
            expect(menu, findsNothing);
            for (final name in ['滤镜', '天空压制']) {
              final label = find.text(name);
              expect(label.hitTestable(), findsOneWidget);
              expect(
                tester.renderObject<RenderParagraph>(label).didExceedMaxLines,
                isFalse,
              );
            }
            await tester.longPress(primary);
            await tester.pumpAndSettle();
            expect(menu, findsOneWidget);
            await tester.tapAt(const Offset(2, 2));
            await tester.pumpAndSettle();
            expect(menu, findsNothing);
            for (final mode in EnhanceMode.values.skip(1)) {
              await c.setEnhanceMode(mode);
              await tester.pumpAndSettle();
              final label = find.text(
                strings.enhanceLabel(mode, compact: true),
              );
              expect(label.hitTestable(), findsOneWidget);
              expect(
                tester.renderObject<RenderParagraph>(label).didExceedMaxLines,
                isFalse,
              );
            }
            await c.setQuickActions(QuickAction.values);
            await tester.pumpAndSettle();
          }
          final upright = tester.getRect(image);
          for (final turns in [0, 1, 2, 3]) {
            c.deviceUiTurns = turns;
            await c.setFocusAssistEnabled(false);
            await tester.pumpAndSettle();
            final scene = tester.getRect(image);
            if (strings.isZh && size.height == 640) {
              final menu = find.byKey(const ValueKey('action-menu'));
              final cross = find.byKey(const ValueKey(QuickAction.crosshair));
              final barriers = find.byType(ModalBarrier).evaluate().length;
              await tester.longPress(cross);
              await tester.pumpAndSettle();
              expect(find.byType(ModalBarrier), findsNWidgets(barriers));
              expect(find.byType(Dialog), findsNothing);
              final strip = _paintRect(tester, menu);
              final bar = tester.getRect(quick);
              expect(strip.height, closeTo(turns.isOdd ? 134 : 108, .001));
              expect(strip.contains(scene.center), isFalse);
              expect(strip.left, greaterThanOrEqualTo(12 - .001));
              expect(strip.right, lessThanOrEqualTo(size.width - 12 + .001));
              expect(
                turns == 2 ? strip.top - bar.bottom : bar.top - strip.bottom,
                closeTo(8, .001),
              );
              expect(find.byKey(const ValueKey('aim-switch')), findsOneWidget);
              expect(tester.getSize(cross), const Size.square(60));
              expect(
                tester
                    .getSize(find.byKey(const ValueKey('mode-switch')))
                    .height,
                38,
              );
              for (final name in ['青', '绿', '白', '黄', '红']) {
                expect(
                  find.descendant(of: menu, matching: find.text(name)),
                  findsOneWidget,
                );
              }
              expect(find.byType(BackdropFilter), findsNothing);
              for (final style in CrosshairStyle.values) {
                expect(find.byKey(ValueKey(style)), findsOneWidget);
              }

              final dot = find.descendant(of: menu, matching: find.text('圆点'));
              await tester.ensureVisible(dot);
              await tester.pumpAndSettle();
              await tester.tap(dot);
              await tester.pumpAndSettle();
              expect(c.layout.crosshairStyle, CrosshairStyle.dot);
              await tester.tap(
                find.byKey(const ValueKey(CrosshairColor.green)),
              );
              await tester.pumpAndSettle();
              expect(c.layout.crosshairColor, CrosshairColor.green);
              expect(menu, findsOneWidget);
              await tester.binding.handlePopRoute();
              await tester.pumpAndSettle();
              expect(menu, findsNothing);
              expect(image, findsOneWidget);
              if (turns.isOdd) {
                await tester.longPress(
                  find.byKey(const ValueKey(QuickAction.plateauHe)),
                );
                await tester.pumpAndSettle();
                expect(
                  _paintRect(tester, menu).width,
                  lessThan(size.width / 2),
                );
                final before = c.plateauHe;
                await tester.tap(
                  find.descendant(
                    of: menu,
                    matching: find.text(before ? '关闭' : '开启'),
                  ),
                );
                await tester.pumpAndSettle();
                expect(c.plateauHe, !before);
                expect(menu, findsOneWidget);
                await tester.binding.handlePopRoute();
                await tester.pumpAndSettle();
                expect(menu, findsNothing);
              }
            }
            expect(scene.size, upright.size);
            expect(scene.width, size.width);
            expect(scene.height, closeTo(size.width * .75, .001));
            expect(
              scene.top,
              closeTo(
                turns == 2 ? size.height - upright.bottom : upright.top,
                .001,
              ),
            );
            expect(reset, findsNothing);
            expect(tester.getSize(top).height, 80);
            expect(data().suppressScale, isTrue);
            expect(
              find.byKey(const ValueKey('portrait-scale')),
              turns.isEven ? findsOneWidget : findsNothing,
            );
            expect(margin, turns.isOdd ? findsOneWidget : findsNothing);
            if (turns.isOdd) expect(tester.getSize(hud).height, 44);
            expect(buildScene(c)!.suppressScale, isFalse);

            await c.setLayout(c.layout.copyWith(showScale: false));
            await tester.pumpAndSettle();
            expect(margin, findsNothing);
            expect(tester.getRect(image), scene);
            await c.setLayout(c.layout.copyWith(showScale: true));
            await c.setFocusAssistEnabled(true);
            await tester.pumpAndSettle();
            c.focusRatio = .85;
            c.focusPeak = 2;
            c.frameTick.value++;
            await tester.pump();
            final percent = tester.widget<Text>(find.text('85%'));
            final progressBar = tester.widget<LinearProgressIndicator>(
              progress,
            );
            expect(
              percent.style?.color,
              c.nightUi ? instrumentNightInk : Colors.white,
            );
            expect(progressBar.value, .85);
            expect(progressBar.borderRadius, BorderRadius.circular(999));
            expect(
              tester.widget<Container>(scaleTrack).decoration,
              isA<BoxDecoration>().having(
                (v) => v.borderRadius,
                'radius',
                BorderRadius.circular(999),
              ),
            );
            expect(
              progressBar.color,
              c.nightUi ? const Color(0xFFD32F2F) : Colors.lightGreenAccent,
            );
            expect(tester.getRect(image), scene);
            if (turns.isOdd) {
              expect(tester.getSize(margin), tester.getSize(focus));
              expect(
                tester.getCenter(margin).dx,
                closeTo(tester.getCenter(focus).dx, .01),
              );
              expect(tester.getSize(hud).height, 72);
              expect(tester.widget<RotatedBox>(hud).quarterTurns, turns);
              final slot = tester.getSize(scaleTrack);
              expect(slot.width, instrumentTrackWidth);
              expect(slot.height, inInclusiveRange(150, 170));
              expect(tester.getSize(progress), Size(slot.height, slot.width));
            }
            final topItems = [
              edit,
              if (turns.isOdd) hud else focus,
              find.text('2x').first,
              find.text(strings.text('LIVE')),
              find.text(strings.text('Shutter…')),
            ];
            final rects = topItems.map(tester.getRect).toList();
            for (var i = 0; i < rects.length; i++) {
              final rect = rects[i];
              expect(rect.overlaps(scene), isFalse);
              final barRect = tester.getRect(top);
              expect(barRect.expandToInclude(rect), barRect);
              for (final other in rects.skip(i + 1)) {
                expect(rect.overlaps(other), isFalse);
              }
            }
            c.setZoomFactor(1);
            await tester.pumpAndSettle();
            expect(find.text('2x'), findsNothing);
            expect(tester.getRect(image), scene);
            c.setZoomFactor(2);
            await tester.pumpAndSettle();
            final quickRect = tester.getRect(quick);
            expect(quickRect.height, 72);
            expect(quickRect.overlaps(scene), isFalse);
            expect(tester.getRect(primary).overlaps(scene), isFalse);
            if (turns == 2) {
              expect(quickRect.bottom, lessThanOrEqualTo(scene.top));
              expect(tester.getRect(edit).top, greaterThan(scene.bottom));
            } else {
              expect(quickRect.top, greaterThanOrEqualTo(scene.bottom));
            }
            expect(
              tester.getRect(find.text('2x').first).left,
              greaterThanOrEqualTo(6),
            );
            expect(
              tester.getRect(find.text('2x').first).right,
              lessThanOrEqualTo(size.width - 6),
            );
            final first = find.byKey(ValueKey(c.quickActions.first));
            final next = find.byKey(ValueKey(c.quickActions[1]));
            expect(first.hitTestable(), findsOneWidget);
            expect(
              tester.getCenter(first).dx > tester.getCenter(next).dx,
              turns == 2,
            );
            if (turns == 2) {
              expect(
                tester.getCenter(primary).dx,
                greaterThan(
                  tester.getCenter(find.text(strings.text('Settings'))).dx,
                ),
              );
            }
            if (turns.isEven) {
              final portrait = find.byKey(const ValueKey('portrait-hud'));
              expect(tester.widget<RotatedBox>(portrait).quarterTurns, turns);
              expect(tester.getSize(scaleTrack), tester.getSize(progress));
              expect(
                tester.getCenter(scaleTrack).dx,
                closeTo(tester.getCenter(progress).dx, .01),
              );
            }
            final track = tester.renderObject<RenderBox>(progress);
            final start = track.localToGlobal(Offset(0, track.size.height / 2));
            final end = track.localToGlobal(
              Offset(track.size.width, track.size.height / 2),
            );
            final marker = find.byKey(const ValueKey('focus-peak-tick'));
            expect(
              (tester.getCenter(marker) - Offset.lerp(start, end, .85)!)
                  .distance,
              lessThan(.001),
            );
            expect(
              Directionality.of(tester.element(progress)),
              TextDirection.ltr,
            );
            if (turns.isOdd) {
              expect(
                turns == 1 ? end.dx > start.dx : end.dx < start.dx,
                isTrue,
              );
              final slot = tester.renderObject<RenderBox>(scaleTrack);
              final high = slot.localToGlobal(Offset(slot.size.width / 2, 0));
              expect(high.dx, closeTo(end.dx, .01));
              expect(
                (high.dy - end.dy).abs(),
                greaterThan(instrumentTrackWidth),
              );
              c.scaleHigh = 43;
              c.frameTick.value++;
              await tester.pump();
              expect(find.text('43.0°'), findsOneWidget);
              final trackSize = track.size;
              await c.setLayout(c.layout.copyWith(showScale: false));
              await tester.pumpAndSettle();
              expect(tester.getSize(hud).height, 44);
              expect(tester.getSize(progress), trackSize);
              await c.setLayout(c.layout.copyWith(showScale: true));
              await tester.pumpAndSettle();
            } else {
              expect(
                turns == 0 ? end.dx > start.dx : end.dx < start.dx,
                isTrue,
              );
            }
            final resetRect = tester.getRect(reset);
            if (turns.isOdd) {
              expect(tester.getSize(reset).height, greaterThanOrEqualTo(200));
              await tester.tapAt(tester.getCenter(progress));
            } else {
              expect(resetRect.width, greaterThanOrEqualTo(180));
              await tester.tap(reset);
            }
            expect(c.focusPeak, 0);
            await tester.pump(const Duration(milliseconds: 60));
            await tester.tap(reset);
            await tester.pumpAndSettle();
            expect(c.focusPeak, 0);
            expect(c.focusRatio, 0);
            expect(capture.pureView, isFalse);
            expect(tester.takeException(), isNull);
          }

          c.deviceUiTurns = 0;
          c.setStreamState(connected: true);
          await tester.pumpAndSettle();
          final boundsBeforeEditing = tester.getRect(image);
          await tester.tap(edit);
          await tester.pumpAndSettle();
          expect(tester.getRect(image), boundsBeforeEditing);
          expect(
            find.text(strings.text('Drag the clock or crosshair to move it.')),
            findsOneWidget,
          );
          c.deviceUiTurns = 3;
          c.setStreamState(connected: true);
          await tester.pumpAndSettle();
          expect(tester.getRect(image), boundsBeforeEditing);
          expect(
            find.text(
              strings.text(
                'Drag the clock or crosshair to move it. Colour bar sits in the margin in landscape.',
              ),
            ),
            findsOneWidget,
          );
          expect(margin.hitTestable(), findsNothing);
          await tester.tap(find.text(strings.text('Done')));
          await tester.pumpAndSettle();
          expect(tester.getRect(image), boundsBeforeEditing);
          expect(margin, findsOneWidget);

          final last = find.byKey(const ValueKey(QuickAction.shutter));
          expect(last.hitTestable(), findsNothing);
          await tester.drag(quick, const Offset(-650, 0));
          await tester.pumpAndSettle();
          expect(last.hitTestable(), findsOneWidget);
          final shutterInk = find.descendant(
            of: last,
            matching: find.byType(InkWell),
          );
          expect(tester.widget<InkWell>(shutterInk).onTap, isNull);
          c.busy = false;
          c.setStreamState(connected: true);
          await tester.pumpAndSettle();
          await tester.tap(last);
          expect(c.shutterCalls, 1);
          final highlight = find.byKey(const ValueKey(QuickAction.highlight));
          final flame = find.descendant(
            of: highlight,
            matching: find.byIcon(Symbols.local_fire_department_rounded),
          );
          await tester.runAsync(() => c.setHighlightSpan(.25));
          await tester.pumpAndSettle();
          await tester.tap(highlight);
          await tester.pumpAndSettle();
          expect(c.highlightSpan, 0);
          expect(tester.widget<Icon>(flame).fill, 0);
          expect(tester.widget<Icon>(flame).weight, 400);
          await tester.tap(highlight);
          await tester.pumpAndSettle();
          expect(c.highlightSpan, .25);
          expect(tester.widget<Icon>(flame).fill, 0);
          expect(tester.widget<Icon>(flame).weight, 500);

          await tester.tap(image);
          await tester.pump(const Duration(milliseconds: 60));
          await tester.tap(image);
          await tester.pumpAndSettle();
          expect(capture.pureView, isTrue);
          expect(data().pureView, isTrue);
          for (final control in [
            top,
            margin,
            edit,
            reset,
            progress,
            quick,
            primary,
            find.text(strings.text('LIVE')),
          ]) {
            expect(control, findsNothing);
          }
          expect(tester.takeException(), isNull);
          await tester.pumpWidget(const SizedBox.shrink());
        },
      );
    }
  }

  testWidgets(
    'dual camera shortcuts share state and closing survives removing both',
    (tester) async {
      final messenger = tester.binding.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(
        SystemChannels.platform,
        (_) async => null,
      );
      addTearDown(
        () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
      );
      SharedPreferences.setMockInitialValues({'shadingHintShown': true});
      final c = _StreamingController();
      final csv = CsvLogger(c);
      final camera = _InactiveVisibleCamera();
      final capture = CaptureService(c, csv, camera);
      final overlay = OverlayEngine(c, camera);
      addTearDown(() {
        overlay.dispose();
        capture.dispose();
        csv.dispose();
        camera.dispose();
        c.dispose();
      });
      await tester.pumpWidget(
        MaterialApp(
          home: ViewerPage(controller: c, capture: capture, overlay: overlay),
        ),
      );
      await tester.pumpAndSettle();

      final primary = find.byKey(const ValueKey('primary-toolbar-action'));

      const rear = MethodChannel('bird/rear');
      final calls = <String>[];
      messenger.setMockMethodCallHandler(rear, (call) async {
        calls.add(call.method);
        return switch (call.method) {
          'list' => [
            {'id': '0', 'logical': true},
          ],
          'start' => {
            'texture': 8,
            'width': 1280,
            'height': 720,
            'turns': 1,
            'max': 8,
            'mode': '系统',
          },
          'stats' => {'frames': 30, 'consumed': 28},
          _ => null,
        };
      });
      addTearDown(() => messenger.setMockMethodCallHandler(rear, null));
      expect(c.primaryToolbarAction, QuickAction.palette);
      expect(c.quickActions, QuickAction.defaults);
      expect(find.text('P9'), findsNothing);
      final quick = find.byKey(const ValueKey(QuickAction.dualCamera));
      final close = find.byKey(const ValueKey('dual-camera-close'));
      final info = find.byKey(const ValueKey('dual-camera-info'));
      expect(info, findsNothing);
      Color? color(Finder key) =>
          (tester
                      .widget<AnimatedContainer>(
                        find
                            .descendant(
                              of: key,
                              matching: find.byType(AnimatedContainer),
                            )
                            .first,
                      )
                      .decoration
                  as BoxDecoration)
              .color;

      Future<void> configure(String name) async {
        await tester.tap(find.text('Settings'));
        await tester.pumpAndSettle();
        final row = find.text('Viewer shortcuts');
        await tester.ensureVisible(row);
        await tester.pumpAndSettle();
        await tester.tap(row);
        await tester.pumpAndSettle();
        final title = find.text('Toolbar shortcut button');
        await tester.ensureVisible(title);
        await tester.pumpAndSettle();
        await tester.tap(title);
        await tester.pumpAndSettle();
        final option = find.descendant(
          of: find.byType(BottomSheet),
          matching: find.text(name),
        );
        await tester.scrollUntilVisible(
          option,
          160,
          scrollable: find.descendant(
            of: find.byType(BottomSheet),
            matching: find.byType(Scrollable),
          ),
        );
        await tester.pumpAndSettle();
        await tester.tap(option);
        await tester.pumpAndSettle();
        final check = find.widgetWithText(CheckboxListTile, 'Dual camera');
        await tester.ensureVisible(check);
        await tester.pumpAndSettle();
        await tester.tap(check);
        await tester.pumpAndSettle();
        await tester.pageBack();
        await tester.pumpAndSettle();
        await tester.pageBack();
        await tester.pumpAndSettle();
      }

      final guide = find.byKey(const ValueKey('dual-center-guide'));
      final pill = find.byKey(const ValueKey('dual-zoom-pill'));
      expect(c.dualCenterGuide, isTrue);
      expect(guide, findsNothing);
      final original = buildScene(c)!;
      await configure('Dual camera');
      expect(find.text('Dual camera'), findsOneWidget);
      expect(find.text('Dual'), findsOneWidget);
      final active = const Color(0xff12263a);
      await tester.tap(primary);
      await tester.pumpAndSettle();
      expect(color(primary), active);
      expect(color(quick), active);
      expect(close, findsNothing);
      expect(info, findsNothing);
      await tester.tap(primary);
      await tester.pumpAndSettle();
      expect(color(primary), isNot(active));
      expect(color(quick), isNot(active));
      expect(calls.last, 'stop');
      await tester.tap(quick);
      await tester.pumpAndSettle();
      expect(color(primary), active);
      expect(guide, findsOneWidget);
      final exported = buildScene(c)!;
      expect(exported.image, same(original.image));
      expect(exported.layout, same(original.layout));
      expect(exported.crop, original.crop);
      expect(exported.overlay, isNull);
      expect(exported.markers.length, original.markers.length);
      await c.setDualCenterGuide(false);
      await tester.pump();
      expect(guide, findsNothing);
      await c.setDualCenterGuide(true);
      await tester.pump(const Duration(seconds: 1));
      await tester.pump();
      expect(find.byKey(const ValueKey('dual-camera-pip')), findsOneWidget);
      expect(pill, findsOneWidget);
      expect(guide, findsOneWidget);
      await tester.tap(find.byType(Texture));
      await tester.pump();
      expect(calls, contains('focus'));
      expect(capture.pureView, isFalse);
      await tester.tap(find.byKey(const ValueKey('dual-pure')));
      await tester.pumpAndSettle();
      expect(capture.pureView, isTrue);
      expect(primary, findsNothing);
      expect(guide, findsOneWidget);
      expect(pill, findsNothing);
      expect(calls.where((v) => v == 'focus'), hasLength(1));
      expect(info, findsNothing);
      expect(close, findsNothing);
      await tester.tap(find.byKey(const ValueKey('dual-pure')));
      await tester.pumpAndSettle();
      expect(capture.pureView, isFalse);
      expect(info, findsNothing);
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(320, 640);
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });
      for (final t in [1, 2, 3, 0]) {
        c.deviceUiTurns = t;
        c.setStreamState(connected: true);
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        expect(info, findsNothing);
      }
      tester.view.physicalSize = const Size(412, 915);
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('dual-camera-pip')));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Arrange display'));
      await tester.pumpAndSettle();
      Future<void> panelTap(String text) async {
        await tester.ensureVisible(find.text(text));
        await tester.pumpAndSettle();
        await tester.tap(find.text(text));
        await tester.pumpAndSettle();
      }

      await panelTap('Calibrate ring');
      expect(pill, findsOneWidget);
      expect(tester.getSize(find.byType(Texture)).width, greaterThan(150));
      final finger = await tester.startGesture(
        tester.getCenter(find.byType(Texture)),
      );
      await finger.moveBy(const Offset(40, 0));
      await tester.pump();
      await finger.moveBy(const Offset(25, 10));
      await tester.pumpAndSettle();
      expect(c.dualGuideIsCentered, isFalse);
      expect(
        find.byWidgetPredicate((w) => w is AnimatedOpacity && w.opacity == .12),
        findsOneWidget,
      );
      await finger.up();
      await tester.pumpAndSettle();
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getDouble('dualGuideX'), c.dualGuidePos.dx);
      expect(prefs.getDouble('dualGuideY'), c.dualGuidePos.dy);
      expect(buildScene(c)!.crop, original.crop);
      expect(buildScene(c)!.overlay, isNull);
      await panelTap('Centre ring');
      expect(c.dualGuideIsCentered, isTrue);
      await panelTap('Done');
      expect(
        tester
            .widget<RearProbeView>(find.byType(RearProbeView))
            .calibratingGuide,
        isFalse,
      );
      tester.view.physicalSize = const Size(800, 600);
      await tester.pumpAndSettle();
      await c.setQuickActions(QuickAction.defaults);
      await tester.pumpAndSettle();
      await configure('Palette');
      expect(c.primaryToolbarAction, QuickAction.palette);
      expect(quick, findsOneWidget);
      expect(calls.where((s) => s == 'stop'), hasLength(1));
      expect(info, findsNothing);
      await configure('Palette');
      expect(c.quickActions, QuickAction.defaults);
      expect(quick, findsNothing);
      expect(calls.where((s) => s == 'stop'), hasLength(2));
      expect(info, findsNothing);
      expect(close, findsNothing);
      expect(find.byType(Texture), findsNothing);
    },
  );

  testWidgets(
    'toolbar choice follows settings and emergency shutter respects readiness',
    (tester) async {
      final messenger = tester.binding.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(
        SystemChannels.platform,
        (_) async => null,
      );
      addTearDown(
        () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
      );
      SharedPreferences.setMockInitialValues({'shadingHintShown': true});
      final c = _StreamingController();
      final csv = CsvLogger(c);
      final camera = _InactiveVisibleCamera();
      final capture = CaptureService(c, csv, camera);
      final overlay = OverlayEngine(c, camera);
      addTearDown(() {
        overlay.dispose();
        capture.dispose();
        csv.dispose();
        camera.dispose();
        c.dispose();
      });
      await tester.pumpWidget(
        MaterialApp(
          home: ViewerPage(controller: c, capture: capture, overlay: overlay),
        ),
      );
      await tester.pumpAndSettle();

      final primary = find.byKey(const ValueKey('primary-toolbar-action'));
      final primaryInk = find.descendant(
        of: primary,
        matching: find.byType(InkWell),
      );
      final primarySurface = find
          .descendant(of: primary, matching: find.byType(AnimatedContainer))
          .first;
      final nextPalette = Palette
          .all[(Palette.all.indexOf(c.palette) + 1) % Palette.all.length];
      final largeSwatch = find.descendant(
        of: primary,
        matching: find.byType(PaletteSwatch),
      );
      final compactSwatch = find.descendant(
        of: find.byKey(const ValueKey(QuickAction.palette)),
        matching: find.byType(PaletteSwatch),
      );
      expect(tester.getSize(largeSwatch), const Size(34, 14));
      expect(tester.getSize(compactSwatch), const Size(22, 10));
      expect(
        tester.widget<PaletteSwatch>(largeSwatch).borderColor,
        Colors.white.withValues(alpha: .2),
      );
      await tester.tap(primary);
      await tester.pumpAndSettle();
      expect(c.palette, nextPalette);
      expect(
        find.descendant(of: primary, matching: find.text(nextPalette.name)),
        findsOneWidget,
      );

      Future<void> choose(String name) async {
        await tester.tap(find.text('Settings'));
        await tester.pumpAndSettle();
        final row = find.text('Viewer shortcuts');
        await tester.ensureVisible(row);
        await tester.pumpAndSettle();
        await tester.tap(row);
        await tester.pumpAndSettle();
        final title = find.text('Toolbar shortcut button');
        await tester.ensureVisible(title);
        await tester.pumpAndSettle();
        await tester.tap(title);
        await tester.pumpAndSettle();
        final option = find.descendant(
          of: find.byType(BottomSheet),
          matching: find.text(name),
        );
        await tester.scrollUntilVisible(
          option,
          160,
          scrollable: find.descendant(
            of: find.byType(BottomSheet),
            matching: find.byType(Scrollable),
          ),
        );
        await tester.pumpAndSettle();
        await tester.tap(option);
        await tester.pumpAndSettle();
        await tester.pageBack();
        await tester.pumpAndSettle();
        await tester.pageBack();
        await tester.pumpAndSettle();
      }

      await choose('Highlight');
      expect(c.primaryToolbarAction, QuickAction.highlight);
      expect(
        find.descendant(of: primary, matching: find.text('Highlight')),
        findsOneWidget,
      );
      await tester.tap(primary);
      await tester.pumpAndSettle();
      expect(
        find.descendant(of: primary, matching: find.text('Hi 20%')),
        findsOneWidget,
      );
      expect(
        (tester.widget<AnimatedContainer>(primarySurface).decoration
                as BoxDecoration)
            .color,
        const Color(0xff12263a),
      );
      await tester.tap(primary);
      await tester.pumpAndSettle();
      expect(c.highlightSpan, 0);

      await choose('Shutter');
      expect(c.primaryToolbarAction, QuickAction.shutter);
      expect(
        find.descendant(of: primary, matching: find.text('Shutter')),
        findsOneWidget,
      );
      await tester.tap(primary);
      expect(c.shutterCalls, 1);
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getString('primaryToolbarAction'), 'shutter');
      final restored = ProbeController(camera: _TestUvcCamera());
      addTearDown(restored.dispose);
      await tester.runAsync(restored.loadPreferences);
      expect(restored.primaryToolbarAction, QuickAction.shutter);

      await tester.tap(find.byTooltip('Arrange display'));
      await tester.pumpAndSettle();
      final panel = find.byType(EditPanel);
      await tester.tap(find.byKey(const ValueKey('edit-tab-1')));
      await tester.pumpAndSettle();
      final emergency = find.descendant(
        of: panel,
        matching: find.text('Shutter'),
      );
      final emergencyInk = find
          .ancestor(of: emergency, matching: find.byType(FilterChip))
          .first;
      await tester.ensureVisible(emergency);
      await tester.tap(emergency);
      expect(c.shutterCalls, 2);

      for (final (busy, connected, calibrating, family) in [
        (true, true, false, CameraFamily.xtherm),
        (false, false, false, CameraFamily.xtherm),
        (false, true, true, CameraFamily.xtherm),
        (false, true, false, CameraFamily.tiny1c),
      ]) {
        c.busy = busy;
        c.family = family;
        c.setStreamState(connected: connected, calibrating: calibrating);
        await tester.pump(const Duration(milliseconds: 200));
        expect(tester.widget<InkWell>(primaryInk).onTap, isNull);
        expect(tester.widget<FilterChip>(emergencyInk).onSelected, isNull);
        await tester.tap(emergency);
        expect(c.shutterCalls, 2);
      }
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  for (final (Size size, bool landscape, Locale locale) in const [
    (Size(320, 640), false, Locale('en')),
    (Size(320, 740), true, Locale('zh')),
  ]) {
    testWidgets('viewer and floating editor fit ${size.width}×${size.height}', (
      tester,
    ) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = size;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      SharedPreferences.setMockInitialValues({
        'shadingHintShown': true,
        'csvEnabled': landscape,
      });
      final controller = _StreamingController();
      controller.layout = controller.layout.copyWith(showCrosshair: false);
      controller.deviceUiTurns = landscape ? 1 : 0;
      final csv = CsvLogger(controller);
      final camera = _InactiveVisibleCamera();
      final capture = landscape
          ? _LiveCaptureService(controller, csv, camera)
          : CaptureService(controller, csv, camera);
      final overlay = OverlayEngine(controller, camera);
      addTearDown(() {
        overlay.dispose();
        capture.dispose();
        csv.dispose();
        camera.dispose();
        controller.dispose();
      });

      await tester.pumpWidget(
        MaterialApp(
          locale: locale,
          supportedLocales: const [Locale('en'), Locale('zh')],
          // ignore: deprecated_member_use
          localizationsDelegates: GlobalMaterialLocalizations.delegates,
          home: ViewerPage(
            controller: controller,
            capture: capture,
            overlay: overlay,
          ),
        ),
      );
      await tester.pumpAndSettle();
      final image = find.byKey(const ValueKey('thermal-image'));
      final quickBar = find.byKey(const ValueKey('quick-actions'));
      final crosshair = find.byKey(const ValueKey(QuickAction.crosshair));
      final rect = tester.getRect(image);
      final bool zh = locale.languageCode == 'zh';
      expect(rect.width / rect.height, closeTo(4 / 3, .001));
      final painter = find.descendant(
        of: image,
        matching: find.byWidgetPredicate(
          (w) => w is CustomPaint && w.painter is ScenePainter,
        ),
      );
      SceneData data() =>
          (tester.widget<CustomPaint>(painter).painter as ScenePainter).data;
      final initialClock = clockRect(rect.size, data());
      final initialBackground = data().image;
      final initialTurns = controller.deviceUiTurns;
      controller.deviceUiTurns = landscape ? 0 : 3;
      controller.setStreamState(connected: true);
      await tester.pumpAndSettle();
      expect(tester.getRect(image), rect);
      expect(data().image, same(initialBackground));
      expect(data().quarterTurns, 0);
      expect(data().uiTurns, controller.deviceUiTurns);
      expect(
        clockRect(rect.size, data()).width,
        closeTo(initialClock.height, .001),
      );
      expect(
        tester
            .widgetList<AnimatedRotation>(find.byType(AnimatedRotation))
            .map((w) => w.turns),
        everyElement(landscape ? 0 : -.25),
      );
      final reset = find.byWidgetPredicate(
        (w) =>
            w is Tooltip && w.message == (zh ? '重置对焦峰值' : 'Reset focus peak'),
      );
      controller.setZoomFactor(1);
      controller.setFocusAssistEnabled(true);
      controller.busy = false;
      controller.deviceUiTurns = initialTurns;
      controller.setStreamState(connected: true);
      await tester.pumpAndSettle();
      expect(quickBar, findsOneWidget);
      expect(find.byKey(const ValueKey(QuickAction.palette)), findsOneWidget);
      if (!landscape) {
        await tester.drag(quickBar, const Offset(-160, 0));
        await tester.pumpAndSettle();
      }
      await tester.ensureVisible(crosshair);
      await tester.tap(crosshair);
      await tester.pumpAndSettle();
      expect(controller.layout.showCrosshair, isTrue);

      await tester.tap(find.byTooltip(zh ? '编辑画面布局' : 'Arrange display'));
      await tester.pumpAndSettle();
      expect(find.byType(EditPanel), findsOneWidget);
      expect(reset.hitTestable(), findsNothing);
      expect(tester.getRect(image), rect);
      expect(quickBar.hitTestable(), findsNothing);
      expect(tester.takeException(), isNull);

      Future<void> tab(int i) async {
        await tester.tap(find.byKey(ValueKey('edit-tab-$i')));
        await tester.pumpAndSettle();
      }

      expect(find.byType(FilterChip), findsWidgets);
      await tab(2);
      expect(find.text(zh ? '观鸟超分' : 'Bird SR'), findsOneWidget);
      await tab(1);
      final highlightLabel = zh ? '高温高亮' : 'Highlight';
      final highlightToggle = find.text(highlightLabel);
      final highlightSlider = find.byWidgetPredicate(
        (w) => w is Slider && w.divisions == 7,
      );
      expect(highlightSlider, findsNothing);
      await tester.ensureVisible(highlightToggle);
      await tester.tap(highlightToggle);
      await tester.pumpAndSettle();
      expect(find.text('$highlightLabel 20%'), findsOneWidget);
      expect(data().palette, same(controller.activePalette));
      expect(controller.palette, same(Palette.iron));
      expect(data().palette, isNot(same(controller.palette)));
      expect(
        tester.widget<EditPanel>(find.byType(EditPanel)).dock,
        landscape ? EditPanelDock.left : EditPanelDock.bottom,
      );

      await tester.ensureVisible(highlightSlider);
      await tester.pumpAndSettle();
      final highlightPrefs = await SharedPreferences.getInstance();
      final slide = await tester.startGesture(
        tester.getCenter(highlightSlider),
      );
      final sliderWidth = tester.getSize(highlightSlider).width;
      await slide.moveBy(
        landscape ? Offset(0, sliderWidth) : Offset(sliderWidth, 0),
      );
      await tester.pumpAndSettle();
      expect(find.text('$highlightLabel 40%'), findsOneWidget);
      expect(highlightPrefs.getDouble('highlightSpan'), 0.20);
      await slide.up();
      await tester.pumpAndSettle();
      expect(highlightPrefs.getDouble('highlightSpan'), 0.40);
      expect(data().palette, same(controller.activePalette));
      expect(tester.takeException(), isNull);
      await tester.ensureVisible(highlightToggle);
      await tester.tap(highlightToggle);
      await tester.pumpAndSettle();
      expect(highlightSlider, findsNothing);
      expect(data().palette, same(controller.palette));

      final gesture = await tester.startGesture(
        rect.center + Offset(20, landscape ? 12 : -10),
      );
      await gesture.moveBy(const Offset(-30, 24));
      await tester.pumpAndSettle();
      final panelOpacity = find.ancestor(
        of: find.byType(EditPanel),
        matching: find.byType(AnimatedOpacity),
      );
      expect(tester.widget<AnimatedOpacity>(panelOpacity).opacity, .12);
      await gesture.up();
      await tester.pumpAndSettle();
      expect(tester.widget<AnimatedOpacity>(panelOpacity).opacity, 1);
      final position = controller.layout.crosshairPos;
      expect(position.dx, closeTo(.5 - 30 / rect.width, 1e-9));
      expect(position.dy, closeTo(.5 + 24 / rect.height, 1e-9));
      await tab(0);
      final resetLayout = find.text(zh ? '重置布局' : 'Reset layout');
      await tester.ensureVisible(resetLayout);
      await tester.tap(resetLayout);
      await tester.pumpAndSettle();
      expect(controller.layout.crosshairPos, position);
      await tab(3);

      if (!landscape) {
        // A visual up step is one pixel on the sensor axis selected by both rotations.
        for (final uiTurns in [0, 1, 2, 3]) {
          for (final imageTurns in [0, 1, 2, 3]) {
            for (final mirror in [false, true]) {
              controller.deviceUiTurns = uiTurns;
              await controller.applySetting('quarterTurns', imageTurns);
              await controller.applySetting('mirror', mirror);
              for (final (arrow, direction) in [
                (
                  '↑',
                  const [
                    Offset(0, -1),
                    Offset(1, 0),
                    Offset(0, 1),
                    Offset(-1, 0),
                  ],
                ),
                (
                  '↓',
                  const [
                    Offset(0, 1),
                    Offset(-1, 0),
                    Offset(0, -1),
                    Offset(1, 0),
                  ],
                ),
                (
                  '←',
                  const [
                    Offset(-1, 0),
                    Offset(0, -1),
                    Offset(1, 0),
                    Offset(0, 1),
                  ],
                ),
                (
                  '→',
                  const [
                    Offset(1, 0),
                    Offset(0, 1),
                    Offset(-1, 0),
                    Offset(0, -1),
                  ],
                ),
              ]) {
                await controller.setLayout(
                  controller.layout.copyWith(
                    crosshairPos: const Offset(.5, .5),
                  ),
                );
                await tester.pumpAndSettle();
                final button = find.text(arrow);
                await tester.ensureVisible(button);
                await tester.tap(button);
                await tester.pumpAndSettle();
                var delta = direction[uiTurns];
                if (mirror) delta = Offset(-delta.dx, delta.dy);
                for (int i = 0; i < imageTurns; i++) {
                  delta = Offset(delta.dy, -delta.dx);
                }
                expect(
                  controller.layout.crosshairPos.dx,
                  closeTo(.5 + delta.dx / 256, 1e-9),
                );
                expect(
                  controller.layout.crosshairPos.dy,
                  closeTo(.5 + delta.dy / 192, 1e-9),
                );
              }
            }
          }
        }
      }
      if (landscape) {
        await controller.setMarginScale(false);
        final layoutBeforeOverlayDrags = controller.layout;
        final collapse = find.byTooltip(zh ? '收起编辑' : 'Collapse editing');
        final expand = find.byTooltip(zh ? '展开编辑' : 'Expand editing');
        await tester.tap(collapse);
        await tester.pumpAndSettle();
        for (final turns in [0, 1, 2, 3]) {
          controller.deviceUiTurns = turns;
          controller.setStreamState(connected: true);
          for (final dragClock in [false, true]) {
            const start = Offset(.8, .8);
            await controller.setLayout(
              layoutBeforeOverlayDrags.copyWith(
                showCrosshair: false,
                clockPos: dragClock ? start : null,
                scalePos: dragClock ? null : start,
              ),
            );
            await tester.pumpAndSettle();
            expect(data().uiTurns, turns);
            final sceneRect = tester.getRect(image);
            final bounds = dragClock ? clockRect : scaleRect;
            Offset position() => dragClock
                ? controller.layout.clockPos
                : controller.layout.scalePos;
            final plate = bounds(sceneRect.size, data());
            final margin = dragClock
                ? clockInset(sceneRect.size)
                : 6 * sceneRect.size.shortestSide / 360;
            final freeW = sceneRect.width - plate.width - 2 * margin;
            final freeH = sceneRect.height - plate.height - 2 * margin;
            if (!dragClock && turns.isOdd) {
              expect(data().suppressScale, isTrue);
              await tester.dragFrom(
                sceneRect.topLeft + plate.center,
                const Offset(-38, -42),
              );
              await tester.pumpAndSettle();
              expect(position(), start);
              continue;
            }
            final direction = turns == 1 ? 1.0 : -1.0;
            final delta = switch (turns) {
              0 => Offset(-.2 * freeW, -.15 * freeH),
              2 => Offset(.2 * freeW, .15 * freeH),
              _ => Offset(.15 * freeW, -.2 * freeH) * direction,
            };
            await tester.dragFrom(sceneRect.topLeft + plate.center, delta);
            await tester.pumpAndSettle();
            expect(
              (bounds(sceneRect.size, data()).center - plate.center - delta)
                  .distance,
              lessThanOrEqualTo(.001),
              reason: '${dragClock ? 'clock' : 'scale'}, turn $turns',
            );
            expect(
              (position() - const Offset(.6, .65)).distance,
              lessThanOrEqualTo(1e-9),
            );

            final drag = await tester.startGesture(
              sceneRect.topLeft + bounds(sceneRect.size, data()).center,
            );
            // Move to (.52, .52) in the UI frame, inside the centre snap zone.
            await drag.moveBy(switch (turns) {
              0 => Offset(-.08 * freeW, -.13 * freeH),
              2 => Offset(.08 * freeW, .13 * freeH),
              _ => Offset(.13 * freeW, -.08 * freeH) * direction,
            });
            await tester.pumpAndSettle();
            expect(position(), const Offset(.5, .5));

            await drag.moveBy(delta * 6);
            await drag.up();
            await tester.pumpAndSettle();
            expect(position(), Offset.zero);
          }
        }
        await tester.tap(expand);
        await controller.setLayout(layoutBeforeOverlayDrags);
        await tester.pumpAndSettle();
      }
      final prefs = await SharedPreferences.getInstance();
      final savedLayout =
          jsonDecode(prefs.getString('layout')!) as Map<String, dynamic>;
      expect(savedLayout['crosshairY'], controller.layout.crosshairPos.dy);

      final centre = find.text(zh ? '准星归中' : 'Centre crosshair');
      await tester.ensureVisible(centre);
      await tester.tap(centre);
      await tester.pumpAndSettle();
      expect(controller.layout.crosshairPos, const Offset(.5, .5));
      await controller.applySetting('quarterTurns', 0);
      await controller.applySetting('mirror', false);
      controller.deviceUiTurns = initialTurns;
      controller.setStreamState(connected: true);
      await tester.pumpAndSettle();

      await tester.tap(find.byTooltip(zh ? '收起编辑' : 'Collapse editing'));
      await tester.pumpAndSettle();
      expect(find.byTooltip(zh ? '展开编辑' : 'Expand editing'), findsOneWidget);
      expect(tester.getRect(image), rect);
      await tester.tap(find.text(zh ? '完成' : 'Done'));
      await tester.pumpAndSettle();
      expect(tester.getRect(image), rect);
      expect(quickBar, findsOneWidget);

      final pointDrag = await tester.startGesture(rect.center);
      await tester.pump(kLongPressTimeout);
      await tester.pump();
      expect(controller.measurePoints, hasLength(1));
      expect(find.byIcon(Symbols.delete_rounded), findsOneWidget);
      expect(reset, findsNothing);
      expect(quickBar, findsOneWidget);
      await pointDrag.moveBy(const Offset(0, 20));
      await pointDrag.up();
      await tester.pumpAndSettle();
      expect(quickBar, findsOneWidget);

      final panel = find.byType(EditPanel);
      final panelSurface = find
          .descendant(of: panel, matching: find.byType(Container))
          .first;
      final arrange = find.byTooltip(zh ? '编辑画面布局' : 'Arrange display');
      final collapse = find.byTooltip(zh ? '收起编辑' : 'Collapse editing');
      final expand = find.byTooltip(zh ? '展开编辑' : 'Expand editing');
      final done = find.widgetWithText(FilledButton, zh ? '完成' : 'Done');
      for (final (turns, dock, closeIcon, openIcon) in [
        (
          0,
          EditPanelDock.bottom,
          Symbols.expand_more_rounded,
          Symbols.expand_less_rounded,
        ),
        (
          1,
          EditPanelDock.left,
          Symbols.chevron_left_rounded,
          Symbols.chevron_right_rounded,
        ),
        (
          2,
          EditPanelDock.bottom,
          Symbols.expand_more_rounded,
          Symbols.expand_less_rounded,
        ),
        (
          3,
          EditPanelDock.right,
          Symbols.chevron_right_rounded,
          Symbols.chevron_left_rounded,
        ),
      ]) {
        controller.deviceUiTurns = turns;
        await controller.setLayout(
          controller.layout.copyWith(crosshairPos: const Offset(.5, .5)),
        );
        await tester.pumpAndSettle();
        final sceneRect = tester.getRect(image);
        await tester.tap(arrange);
        await tester.pumpAndSettle();
        final surface = tester.getRect(panelSurface);
        expect(tester.widget<EditPanel>(panel).dock, dock);
        if (turns == 0) {
          expect(surface.bottom, greaterThan(sceneRect.bottom));
          expect(surface.bottom, closeTo(size.height - 4, .001));
        } else {
          expect(surface.top, lessThan(sceneRect.top));
          expect(surface.top, closeTo(4, .001));
        }
        if (turns.isOdd) {
          expect(
            tester.getSize(panelSurface).height,
            greaterThan(size.width * .85),
          );
          expect(surface.width, closeTo(size.width - 8, .001));
          expect(surface.height, closeTo(size.height * .36, .001));
        }
        expect(surface.contains(sceneRect.center), isFalse);
        expect(tester.getRect(image), sceneRect);
        expect(
          find.descendant(of: collapse, matching: find.byIcon(closeIcon)),
          findsOneWidget,
        );
        final collapseCenter = tester.getCenter(collapse);
        final doneCenter = tester.getCenter(done);
        await tester.tap(collapse);
        await tester.pumpAndSettle();
        final capsule = tester.getRect(panelSurface);
        expect(
          find.descendant(of: expand, matching: find.byIcon(openIcon)),
          findsOneWidget,
        );
        expect(capsule.contains(sceneRect.center), isFalse);
        if (turns.isOdd) {
          expect(capsule.width, lessThan(surface.width / 2));
          final buttons = find.descendant(
            of: panel,
            matching: find.byType(Row),
          );
          expect(
            capsule.height,
            closeTo(tester.getSize(buttons).width + 18, .001),
          );
          expect(capsule.height, lessThan(surface.height));
          expect(
            (tester.getCenter(expand) - collapseCenter).distance,
            lessThan(.001),
          );
          expect(
            (tester.getCenter(done) - doneCenter).distance,
            lessThan(.001),
          );
        }
        expect(tester.getRect(image), sceneRect);

        // This physical drag must pass through the folded panel's empty area.
        final drag = await tester.startGesture(sceneRect.center);
        const delta = Offset(-25, -15);
        await drag.moveBy(delta);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 150));
        expect(tester.widget<AnimatedOpacity>(panelOpacity).opacity, .12);
        expect(
          controller.layout.crosshairPos.dx,
          closeTo(.5 + delta.dx / sceneRect.width, 1e-9),
        );
        expect(
          controller.layout.crosshairPos.dy,
          closeTo(.5 + delta.dy / sceneRect.height, 1e-9),
        );
        expect(tester.getRect(image), sceneRect);

        // Disconnect or calibrate while the pointer is still down.
        final calibrating = turns.isOdd != landscape;
        controller.setStreamState(
          connected: calibrating,
          calibrating: calibrating,
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 150));
        expect(image, findsNothing);
        expect(tester.widget<AnimatedOpacity>(panelOpacity).opacity, 1);
        expect(done.hitTestable(), findsOneWidget);
        await drag.up();
        controller.setStreamState(connected: true);
        await tester.pumpAndSettle();
        expect(tester.getRect(image), sceneRect);
        await tester.tap(done);
        await tester.pumpAndSettle();
        expect(panel, findsNothing);
        expect(tester.getRect(image), sceneRect);
        expect(tester.takeException(), isNull);
      }

      await controller.setQuickActions([]);
      await tester.pumpAndSettle();
      expect(quickBar, findsNothing);
      expect(prefs.getStringList('quickActions'), isEmpty);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }
}
