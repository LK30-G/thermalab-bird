import 'dart:convert';
import 'dart:ui' as ui;

// The viewer still uses the SDK Material widgets.
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_ffi_uvc/flutter_ffi_uvc.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:t2s_thermal/app/edit_panel.dart';
import 'package:t2s_thermal/app/quick_actions.dart';
import 'package:t2s_thermal/app/viewer_page.dart';
import 'package:t2s_thermal/capture/capture_service.dart';
import 'package:t2s_thermal/capture/csv_logger.dart';
import 'package:t2s_thermal/overlay/overlay_engine.dart';
import 'package:t2s_thermal/overlay/visible_camera.dart';
import 'package:t2s_thermal/probe/probe_controller.dart';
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
  bool get streaming => true;

  @override
  bool get calibrationPending => false;
}

void main() {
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
      SharedPreferences.setMockInitialValues({'shadingHintShown': true});
      final controller = _StreamingController();
      final csv = CsvLogger(controller);
      final camera = _InactiveVisibleCamera();
      final capture = CaptureService(controller, csv, camera);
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
      expect(rect.width / rect.height, closeTo(4 / 3, .001));
      if (landscape) {
        expect(rect.height, size.height);
        expect(tester.getRect(quickBar).right, lessThan(size.width - 96));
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

      final bool zh = locale.languageCode == 'zh';
      await tester.tap(find.byTooltip(zh ? '编辑画面布局' : 'Arrange display'));
      await tester.pumpAndSettle();
      expect(find.byType(EditPanel), findsOneWidget);
      expect(tester.getRect(image), rect);
      expect(quickBar, findsNothing);
      expect(tester.takeException(), isNull);

      final gesture = await tester.startGesture(rect.center);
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
      expect(position.dx, lessThan(.5));
      expect(position.dy, greaterThan(.5));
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

      await controller.setQuickActions([]);
      await tester.pumpAndSettle();
      expect(quickBar, findsNothing);
      expect(prefs.getStringList('quickActions'), isEmpty);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }
}
