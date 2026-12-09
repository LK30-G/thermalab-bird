import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

// The viewer still uses the SDK Material widgets.
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter/gestures.dart' show kLongPressTimeout;
import 'package:flutter/services.dart';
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
import 'package:t2s_thermal/app/quick_actions.dart';
import 'package:t2s_thermal/app/viewer_page.dart';
import 'package:t2s_thermal/capture/capture_service.dart';
import 'package:t2s_thermal/capture/csv_logger.dart';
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

class _InactiveVisibleCamera extends VisibleCamera {
  @override
  Future<void> stop() async {}
}

class _StreamingController extends ProbeController {
  _StreamingController() : super(camera: _TestUvcCamera()) {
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

  @override
  bool calibrationPending = false;

  void setStreamState({required bool connected, bool calibrating = false}) {
    streaming = connected;
    calibrationPending = calibrating;
    notifyListeners();
  }
}

class _LiveCaptureService extends CaptureService {
  _LiveCaptureService(super.controller, super.csv, super.camera);

  @override
  bool get streaming => true;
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

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'gravity mapping covers every angle, including dead bands and inversion',
    () {
      for (final current in [0, 1, 3]) {
        for (int angle = -1; angle <= 360; angle++) {
          final expected = switch (angle) {
            >= 0 && <= 30 || >= 330 && <= 359 => 0,
            >= 60 && <= 120 => 3,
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
        DeviceOrientation.landscapeLeft,
        DeviceOrientation.landscapeRight,
      ]);
      expect(ScreenOrientationMode.landscape.orientations, [
        DeviceOrientation.landscapeLeft,
        DeviceOrientation.landscapeRight,
      ]);
      expect(ScreenOrientationMode.portrait.orientations, [
        DeviceOrientation.portraitUp,
      ]);
    },
  );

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
    for (final turns in [1, 3]) {
      expect(await pixels(scene(turns)), original);
      final rotated = scene(turns, labels: true);
      expect(await pixels(rotated), isNot(uprightLabels));
      final clock = clockRect(size, rotated);
      final scale = scaleRect(size, rotated);
      expect(clock.width, closeTo(clockRect(size, scene(0)).height, .001));
      expect(scale.width, closeTo(scaleRect(size, scene(0)).height, .001));
      expect(scale.height, closeTo(scaleRect(size, scene(0)).width, .001));
      expect(clock.bottom, lessThanOrEqualTo(size.height));
      expect(scale.right, lessThanOrEqualTo(size.width));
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
    Finder exportButton(String tooltip) => find.byWidgetPredicate(
      (w) => w is IconButton && w.tooltip == tooltip,
    );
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
      controller.busy = true;
      controller.status = 'Shutter correction…';
      for (final turns in [1, 3]) {
        controller.deviceUiTurns = turns;
        controller.setStreamState(connected: true);
        await tester.pumpAndSettle();
        final shortcuts = tester.getRect(quickBar);
        expect(shortcuts.height, greaterThan(220));
        final clock = clockRect(rect.size, data()).shift(rect.topLeft);
        expect(
          shortcuts.overlaps(clock),
          isFalse,
          reason: '$turns: $shortcuts vs $clock',
        );
        final badge = find.text(zh ? '快门校准中…' : 'Shutter…');
        expect(shortcuts.overlaps(tester.getRect(badge)), isFalse);
        final visibleShortcuts = QuickAction.defaults.where(
          (action) =>
              find.byKey(ValueKey(action)).hitTestable().evaluate().isNotEmpty,
        );
        expect(visibleShortcuts.length, greaterThanOrEqualTo(3));
      }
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
      expect(tester.getRect(image), rect);
      expect(quickBar, findsNothing);
      expect(tester.takeException(), isNull);

      final gesture = await tester.startGesture(
        rect.center + const Offset(20, -10),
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
      await tester.tap(find.text(zh ? '重置布局' : 'Reset layout'));
      await tester.pumpAndSettle();
      expect(controller.layout.crosshairPos, position);

      if (!landscape) {
        // A visual up step is one pixel on the sensor axis selected by both rotations.
        for (final uiTurns in [0, 1, 3]) {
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
      expect(find.byIcon(Icons.delete_outline), findsOneWidget);
      expect(quickBar, findsNothing);
      await pointDrag.moveBy(const Offset(0, 20));
      await pointDrag.up();
      await tester.pumpAndSettle();
      expect(quickBar, findsOneWidget);

      // Hold the pointer down while the thermal gesture widget is removed.
      // Exercise a lost USB stream in portrait and calibration in landscape.
      await tester.tap(find.byTooltip(zh ? '编辑画面布局' : 'Arrange display'));
      await tester.pumpAndSettle();
      final interruptedDrag = await tester.startGesture(rect.center);
      await interruptedDrag.moveBy(const Offset(-25, -15));
      await tester.pump(const Duration(milliseconds: 150));
      expect(tester.widget<AnimatedOpacity>(panelOpacity).opacity, .12);
      controller.setStreamState(connected: landscape, calibrating: landscape);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 150));
      expect(image, findsNothing);
      expect(tester.widget<AnimatedOpacity>(panelOpacity).opacity, 1);
      final done = find.text(zh ? '完成' : 'Done');
      expect(done.hitTestable(), findsOneWidget);
      await tester.tap(done);
      await interruptedDrag.up();
      controller.setStreamState(connected: true);
      await tester.pumpAndSettle();
      expect(find.byType(EditPanel), findsNothing);

      await controller.setQuickActions([]);
      await tester.pumpAndSettle();
      expect(quickBar, findsNothing);
      expect(prefs.getStringList('quickActions'), isEmpty);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }
}
