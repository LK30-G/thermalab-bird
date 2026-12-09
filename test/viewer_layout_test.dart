import 'dart:async';
import 'dart:convert';
import 'dart:ui' as ui;

// The viewer still uses the SDK Material widgets.
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter/gestures.dart' show kLongPressTimeout;
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_ffi_uvc/flutter_ffi_uvc.dart';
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
import 'package:t2s_thermal/render/palette.dart';
import 'package:t2s_thermal/render/scene_painter.dart';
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

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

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
    expect(requests, [
      ScreenOrientationMode.auto.orientations.map((o) => o.toString()).toList(),
    ]);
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

  for (final (Size size, bool landscape, Locale locale) in const [
    (Size(320, 640), false, Locale('en')),
    (Size(740, 320), true, Locale('zh')),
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
      if (landscape) {
        expect(rect.height, size.height);
        controller.status = 'Shutter correction…';
        controller.busy = true;
        controller.setStreamState(connected: true);
        await tester.pumpAndSettle();
        final Rect shortcuts = tester.getRect(quickBar);
        expect(shortcuts.right, lessThan(size.width - 96));
        for (final label in ['直播', '快门校准中…', 'CSV']) {
          final badge = tester.getRect(find.text(label));
          expect(badge.bottom, lessThan(shortcuts.top));
        }
        final scene =
            tester
                    .widget<CustomPaint>(
                      find.descendant(
                        of: image,
                        matching: find.byWidgetPredicate(
                          (w) => w is CustomPaint && w.painter is ScenePainter,
                        ),
                      ),
                    )
                    .painter!
                as ScenePainter;
        final clock = clockRect(rect.size, scene.data).shift(rect.topLeft);
        expect(shortcuts.overlaps(clock), isFalse);
        expect(tester.takeException(), isNull);
        controller.busy = false;
        controller.setStreamState(connected: true);
        await tester.pumpAndSettle();
      }
      expect(quickBar, findsOneWidget);
      expect(find.byKey(const ValueKey(QuickAction.palette)), findsOneWidget);
      if (!landscape) {
        await tester.drag(quickBar, const Offset(-160, 0));
        await tester.pumpAndSettle();
      }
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

      await controller.applySetting('quarterTurns', 1);
      await controller.applySetting('mirror', true);
      await controller.applySetting('viewTurns', 1);
      await tester.pumpAndSettle();
      final up = find.text('↑');
      await tester.ensureVisible(up);
      await tester.tap(up);
      await tester.pumpAndSettle();
      expect(controller.layout.crosshairPos.dx, closeTo(position.dx, 1e-9));
      expect(
        controller.layout.crosshairPos.dy,
        closeTo(position.dy - 1 / 192, 1e-9),
      );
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
      await controller.applySetting('viewTurns', 0);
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
