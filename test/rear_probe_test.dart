import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:t2s_thermal/app/rear_probe.dart';
import 'package:t2s_thermal/app/night_ui.dart';
// ignore: deprecated_member_use
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:t2s_thermal/probe/probe_controller.dart';

class _Probe implements ProbeController {
  Completer<bool>? permission;
  bool granted = true;
  @override
  Future<bool> ensureCameraPermission() async =>
      permission?.future ?? Future.value(granted);
  @override
  final frameTick = ValueNotifier<int>(10);
  @override
  int framesReceived = 10;
  @override
  int skippedLiveRenders = 0;
  @override
  int sequenceGaps = 0;
  @override
  double fps = 25;
  @override
  bool streaming = true;
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  test('guide display and inverse drag use the 1x texture baseline', () {
    const center = Offset(.5, .5);
    for (final zoom in [1, 3, 6, 8]) {
      expect(dualGuideDisplayPosition(center, zoom), (
        pos: center,
        clipped: false,
      ));
    }
    final three = dualGuideDisplayPosition(const Offset(.55, .48), 3);
    expect(three.pos.dx, closeTo(.65, 1e-6));
    expect(three.pos.dy, closeTo(.44, 1e-6));
    expect(three.clipped, isFalse);
    expect(dualGuideDisplayPosition(const Offset(.65, .5), 6), (
      pos: const Offset(.94, .5),
      clipped: true,
    ));
    const size = Size(100, 200), delta = Offset(30, -60);
    expect(applyDualGuideDrag(center, delta, size, 1), const Offset(.8, .2));
    expect(applyDualGuideDrag(center, delta, size, 3), const Offset(.6, .4));
    expect(
      applyDualGuideDrag(center, delta * 10, size, 1),
      const Offset(.95, .05),
    );
    expect(applyDualGuideDrag(center, delta, Size.zero, 3), center);
  });
  test('only offer supported fixed ratios', () {
    expect(probeZoomSteps(1), [1]);
    expect(probeZoomSteps(5), [1, 3]);
    expect(probeZoomSteps(8), [1, 3, 6, 8]);
    expect(probeZoomSteps(10), [1, 3, 6, 10]);
  });

  testWidgets(
    'cancel a pending open, ignore its late result and recover diagnostics after failure',
    (tester) async {
      final probe = RearProbeController(controller: _Probe());
      final messenger = tester.binding.defaultBinaryMessenger;
      const channel = MethodChannel('bird/rear');
      final opening = Completer<Object?>();
      int starts = 0, stops = 0;
      messenger.setMockMethodCallHandler(channel, (call) async {
        if (call.method == 'list') {
          return [
            {'id': '0', 'logical': true},
            {'id': '0', 'physical': '7', 'mm': '22'},
          ];
        }
        if (call.method == 'stop') stops++;
        if (call.method == 'start') {
          starts++;
          if (starts == 1) return opening.future;
          if (call.arguments['physical'] == '7') {
            throw PlatformException(code: 'failed', message: 'lens failed');
          }
          return {
            'texture': 9,
            'width': 1280,
            'height': 720,
            'turns': 1,
            'max': 1,
          };
        }
        return null;
      });
      addTearDown(() {
        probe.dispose();
        messenger.setMockMethodCallHandler(channel, null);
      });
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: RearProbeView(
              probe: probe,
              showCenterGuide: true,
              turns: 0,
              controls: false,
              thermal: const Text('T2'),
            ),
          ),
        ),
      );
      final pending = probe.toggle();
      await tester.pump();
      await tester.pump();
      expect(starts, 1);
      expect(probe.busy, isTrue);
      expect(find.text('Cancel'), findsNothing);
      expect(find.byIcon(Icons.info_outline), findsNothing);
      await probe.toggle();
      opening.complete({'texture': 8});
      await pending;
      await tester.pump();
      expect(probe.running, isFalse);
      expect(stops, 1);
      expect(find.byIcon(Icons.info_outline), findsNothing);
      await probe.toggle();
      await tester.pump();
      expect(probe.active, isTrue);
      unawaited(
        showRearProbeDetailsDialog(
          tester.element(find.byType(RearProbeView)),
          probe,
          uiTurns: 0,
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.textContaining('0 / 7').first);
      await tester.pumpAndSettle();
      expect(probe.running, isFalse);
      expect(probe.error, contains('lens failed'));
      expect(probe.buildReport(uiTurns: 0), contains('lens failed'));
      unawaited(
        showRearProbeDetailsDialog(
          tester.element(find.byType(RearProbeView)),
          probe,
          uiTurns: 0,
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Dual camera diagnostics'), findsOneWidget);
      expect(find.text('Copy diagnostics'), findsOneWidget);
      expect(find.text('Try 480p / 15'), findsOneWidget);
      await tester.ensureVisible(find.text('Dismiss error'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Dismiss error'));
      await tester.pumpAndSettle();
      expect(probe.error, isNull);
      expect(find.byIcon(Icons.info_outline), findsNothing);
      expect(find.text('P9'), findsNothing);
    },
  );

  testWidgets(
    'statistics refresh the open report without rebuilding camera controls',
    (tester) async {
      final probe = RearProbeController(controller: _Probe());
      const channel = MethodChannel('bird/rear');
      final messenger = tester.binding.defaultBinaryMessenger;
      int samples = 0;
      messenger.setMockMethodCallHandler(
        channel,
        (call) async => switch (call.method) {
          'list' => [
            {'id': '0', 'logical': true},
          ],
          'start' => {
            'texture': 8,
            'width': 1280,
            'height': 720,
            'turns': 1,
            'max': 5.0,
            'mode': '系统',
          },
          'stats' => {'frames': 30, 'consumed': 28, 'afState': ++samples},
          _ => null,
        },
      );
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      addTearDown(probe.dispose);
      await tester.pumpWidget(
        const MaterialApp(home: Scaffold(body: Text('open'))),
      );
      await probe.start();
      await tester.pump(const Duration(seconds: 1));
      expect(probe.firstMs, isNotNull);
      int rebuilds = 0;
      probe.addListener(() => rebuilds++);
      final before = probe.statsTick.value;
      unawaited(
        showRearProbeDetailsDialog(
          tester.element(find.text('open')),
          probe,
          uiTurns: 0,
        ),
      );
      await tester.pumpAndSettle();
      expect(find.textContaining('afState=1'), findsOneWidget);
      expect(find.text('Test lens 3×'), findsOneWidget);
      expect(find.text('Unavailable 10×'), findsOneWidget);
      for (int i = 0; i < 3; i++) {
        await tester.pump(const Duration(seconds: 1));
        await tester.pump();
      }
      expect(rebuilds, 0);
      expect(probe.statsTick.value - before, greaterThanOrEqualTo(3));
      expect(find.textContaining('afState=4'), findsOneWidget);
      Navigator.of(tester.element(find.byType(SimpleDialog))).pop();
      await tester.pumpAndSettle();
    },
  );

  _interactionTests();
  for (final sensor in [0, 1, 2, 3]) {
    _testSensor(sensor);
  }
}

void _testSensor(int sensor) {
  testWidgets(
    'sensor $sensor: permission, four UI orientations, swap, zoom and release',
    (tester) async {
      final c = _Probe()..granted = false;
      final probe = RearProbeController(controller: c);
      addTearDown(probe.dispose);
      int taps = 0;
      final calls = <String>[];
      const channel = MethodChannel('bird/rear');
      final messenger = tester.binding.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(channel, (call) async {
        calls.add(call.method);
        return switch (call.method) {
          'list' => [
            {'id': '0', 'logical': true},
          ],
          'start' => {
            'texture': 8,
            'width': 1280,
            'height': 720,
            'turns': sensor,
            'max': 5.0,
            'mode': '系统',
          },
          'stats' => {'frames': 30, 'consumed': 28},
          _ => null,
        };
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      Future<void> layout(int turns) => tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: RearProbeView(
              probe: probe,
              showCenterGuide: true,
              controls: false,
              turns: turns,
              thermal: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: () => taps++,
                child: const Text('T2'),
              ),
            ),
          ),
        ),
      );
      await layout(3);
      expect(find.text('P9'), findsNothing);
      await probe.toggle();
      await tester.pump();
      expect(calls, isNot(contains('start')));
      c.granted = true;
      expect(find.text('P9'), findsNothing);
      await probe.toggle();
      await tester.pump();
      expect(find.byType(Texture), findsOneWidget);
      final pip = find.byKey(const ValueKey('dual-camera-pip'));
      expect(pip, findsNothing);
      expect(probe.rearMain, isFalse);
      expect(
        tester.getSize(find.byType(RearProbeView)),
        tester.getSize(find.text('T2')),
      );
      expect(find.text('10×系统'), findsNothing);
      expect(find.byKey(const ValueKey('dual-zoom-pill')), findsNothing);
      await probe.setZoom(3);
      await tester.pump();
      expect(calls, contains('zoom'));
      c.framesReceived++;
      c.frameTick.value++;
      await tester.pump(const Duration(seconds: 1));
      await tester.pump();
      expect(probe.summary, contains('并行'));
      expect(find.textContaining('并行'), findsNothing);
      expect(find.byIcon(Icons.swap_horiz), findsNothing);
      expect(find.byKey(const ValueKey('dual-zoom-pill')), findsNothing);
      expect(find.byKey(const ValueKey('dual-camera-info')), findsNothing);
      Future<void> verifyTexture(double fraction) async {
        for (final turns in [0, 1, 2, 3]) {
          await layout(turns);
          final box = tester.renderObject<RenderBox>(find.byType(Texture));
          // Camera2 UVs are already transformed. No additional turn or mirror
          // may be introduced by an ancestor of the Flutter texture.
          final origin = box.localToGlobal(Offset.zero);
          expect(
            box.localToGlobal(const Offset(1, 0)) - origin,
            const Offset(1, 0),
          );
          expect(
            box.localToGlobal(const Offset(0, 1)) - origin,
            const Offset(0, 1),
          );
          final viewport = tester.getSize(find.byType(RearProbeView));
          final expected = applyBoxFit(
            BoxFit.contain,
            sensor.isOdd ? const Size(720, 1280) : const Size(1280, 720),
            viewport * fraction,
          ).destination;
          expect(box.size.width, closeTo(expected.width, 0.01));
          expect(box.size.height, closeTo(expected.height, 0.01));
        }
      }

      await verifyTexture(1);
      final before = tester.getSize(find.byType(Texture));
      await tester.tap(pip);
      await tester.pump();
      expect(
        tester.getSize(find.byType(Texture)).width,
        lessThan(before.width),
      );
      await verifyTexture(.32);
      await tester.tap(pip);
      await tester.pump();
      expect(probe.rearMain, isTrue);
      expect(taps, 0);
      await tester.tap(pip);
      await tester.pump();
      expect(probe.rearMain, isFalse);
      expect(calls.where((s) => s == 'start'), hasLength(1));
      expect(find.byKey(const ValueKey('dual-camera-close')), findsNothing);
      await probe.toggle();
      await tester.pump();
      expect(probe.firstMs, isNull);
      expect(probe.swapMs, isNull);
      expect(calls.last, 'stop');
      expect(find.byIcon(Icons.info_outline), findsNothing);
      await probe.toggle();
      await tester.pump();
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      await tester.pump();
      expect(calls.last, 'stop');
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pump();
      expect(find.byType(Texture), findsNothing);
    },
  );
}

void _interactionTests() {
  for (final ev in [false, true]) {
    testWidgets(
      'delayed permission, texture focus, swap and EV supported=$ev',
      (tester) async {
        final permission = Completer<bool>();
        final c = _Probe()..permission = permission;
        final probe = RearProbeController(controller: c);
        final messenger = tester.binding.defaultBinaryMessenger;
        const channel = MethodChannel('bird/rear');
        final focus = <Map>[];
        final exposure = <int>[];
        int doubles = 0;
        messenger.setMockMethodCallHandler(channel, (call) async {
          switch (call.method) {
            case 'list':
              return [
                {'id': '0', 'logical': false},
              ];
            case 'start':
              return {
                'texture': 9,
                'width': 1280,
                'height': 720,
                'turns': 1,
                'mode': '数字',
                'max': 8.0,
                'evMin': ev ? -6 : 0,
                'evMax': ev ? 6 : 0,
                'evStep': 1 / 3,
              };
            case 'stats':
              return {
                'frames': 30,
                'consumed': 30,
                'ev': exposure.lastOrNull ?? 0,
                'afState': 4,
              };
            case 'ev':
              exposure.add(call.arguments as int);
              return call.arguments;
            case 'focus':
              focus.add(call.arguments as Map);
              return true;
            default:
              return null;
          }
        });
        addTearDown(() {
          probe.dispose();
          messenger.setMockMethodCallHandler(channel, null);
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = const Size(360, 520);
        final texture = find.byType(Texture);
        Finder key(String name) => find.byKey(ValueKey('dual-$name'));
        final pip = key('camera-pip'),
            guide = key('center-guide'),
            pill = key('zoom-pill');
        final close = key('camera-close'), info = key('camera-info');
        Offset? changed, committed;
        Future<void> layout({
          int turns = 0,
          bool night = false,
          String language = 'en',
          bool ring = true,
          bool controls = true,
          bool calibrating = false,
        }) async {
          await tester.pumpWidget(
            MaterialApp(
              theme: birdTheme(nightUi: night),
              locale: Locale(language),
              supportedLocales: const [Locale('zh'), Locale('en')],
              // ignore: deprecated_member_use
              localizationsDelegates: GlobalMaterialLocalizations.delegates,
              home: Scaffold(
                body: RearProbeView(
                  probe: probe,
                  controls: controls,
                  calibratingGuide: calibrating,
                  onGuidePosChanged: (pos) => changed = pos,
                  onGuidePosCommitted: (pos) => committed = pos,
                  turns: turns,
                  showCenterGuide: ring,
                  onTogglePureView: () => doubles++,
                  thermal: const Center(
                    child: AspectRatio(
                      key: ValueKey('thermal'),
                      aspectRatio: 4 / 3,
                    ),
                  ),
                ),
              ),
            ),
          );
          await tester.pumpAndSettle();
        }

        final thermal = find.byKey(const ValueKey('thermal'));
        await layout();
        final original = tester.getRect(thermal);
        final pending = probe.start();
        await tester.pump(const Duration(seconds: 10));
        expect(probe.busy, isTrue);
        permission.complete(true);
        await pending;
        await tester.pump();
        expect(probe.firstMs, isNull);
        expect(pill, findsNothing);
        await probe.setZoom(3);
        expect(probe.error, isNull);
        await tester.pump(const Duration(seconds: 1));
        await tester.pump();
        expect(probe.rearMain, isTrue);
        expect(pill, findsOneWidget);
        expect(find.text('Digital'), findsOneWidget);
        for (final night in [false, true]) {
          for (final language in ['en', 'zh']) {
            for (int t = 0; t < 4; t++) {
              await layout(turns: t, language: language, night: night);
              expect(tester.takeException(), isNull);
              final rgb = tester.getRect(texture);
              final center = tester.getCenter(guide);
              expect(center, rgb.center);
              final colors = night ? const Color(0xFFEF9A9A) : Colors.white;
              expect(close, findsNothing);
              expect(info, findsNothing);
              expect(tester.getRect(guide), rgb);
              expect(tester.widget<Text>(find.text('1×')).style!.color, colors);
              expect(
                tester.getRect(pill).overlaps(tester.getRect(pip)),
                isFalse,
              );
              expect(tester.getRect(pill).height, lessThanOrEqualTo(30));
              expect(tester.getRect(pill).top, t == 2 ? 8 : 483);
              await tester.tap(pip);
              await tester.pump();
              expect(tester.getRect(thermal), original);
              expect(tester.getRect(guide), tester.getRect(texture));
              expect(
                tester.getSize(guide).width,
                closeTo(rgb.width * .32, .01),
              );
              await tester.tap(pip);
              await tester.pump();
            }
          }
        }
        expect(focus, isEmpty);
        await layout(controls: false, calibrating: true);
        expect(pill, findsOneWidget);
        await tester.drag(texture, const Offset(50, 25));
        await tester.pump();
        expect(changed, isNotNull);
        expect(committed, changed);
        await tester.tap(texture);
        await tester.pump(const Duration(milliseconds: 60));
        await tester.tap(texture);
        await tester.pump(const Duration(milliseconds: 400));
        expect(focus, isEmpty);
        expect(doubles, 0);
        await layout(ring: false, controls: false);
        expect(guide, findsNothing);
        expect(pill, findsNothing);
        expect(close, findsNothing);
        expect(info, findsNothing);
        await layout();
        await tester.tap(texture);
        await tester.pump(const Duration(milliseconds: 60));
        await tester.tap(texture);
        await tester.pumpAndSettle();
        expect(doubles, 1);
        expect(focus, isEmpty);
        Future<void> tapFocus() async {
          final rect = tester.getRect(texture);
          await tester.tapAt(
            rect.topLeft + Offset(.25 * rect.width, .65 * rect.height),
          );
          await tester.pump(const Duration(milliseconds: 350));
          await tester.pumpAndSettle();
          expect(focus.last['x'], closeTo(.25, .001));
          expect(focus.last['y'], closeTo(.65, .001));
          expect(key('focus-ev-overlay'), findsOneWidget);
        }

        await tapFocus();
        if (!ev) {
          expect(find.byType(Slider), findsNothing);
          expect(key('ev-reset'), findsNothing);
        } else {
          final slider = find.byType(Slider);
          final drag = await tester.startGesture(tester.getCenter(slider));
          await drag.moveBy(const Offset(0, -36));
          await tester.pump(const Duration(milliseconds: 1500));
          expect(slider, findsOneWidget);
          await drag.up();
          await tester.pumpAndSettle();
          expect(exposure.last, greaterThan(0));
          expect(exposure.toSet().length, exposure.length);
          await tester.tap(key('ev-reset'));
          await tester.pump();
          expect(exposure.last, 0);
          await probe.setEv(20);
          expect(exposure.last, 6);
          await tester.tap(find.text('8×'));
          await tester.pump();
          expect(probe.zoom, 8);
          expect(probe.evIndex, 6);
        }
        await tester.pump(const Duration(milliseconds: 900));
        expect(key('focus-ev-overlay'), findsOneWidget);
        await tester.pump(const Duration(milliseconds: 150));
        await tester.pumpAndSettle();
        expect(key('focus-ev-overlay'), findsNothing);
        if (ev) {
          expect(probe.actualEv, 6);
          expect(probe.buildReport(uiTurns: 0), contains('actual=6'));
          await tester.tap(key('ev-badge'));
          await tester.pump();
          expect(exposure.last, 0);
          expect(key('ev-badge'), findsNothing);
          for (int t = 0; t < 4; t++) {
            await layout(turns: t);
            await tapFocus();
            final slider = find.byType(Slider);
            expect(
              tester.getRect(slider).overlaps(tester.getRect(pip)),
              isFalse,
            );
            await tester.drag(
              slider,
              const [
                Offset(0, -38),
                Offset(38, 0),
                Offset(0, 38),
                Offset(-38, 0),
              ][t],
            );
            await tester.pumpAndSettle();
            expect(probe.evIndex, greaterThan(0));
            await tester.tap(key('ev-reset'));
            await tester.pump();
            expect(probe.evIndex, 0);
            await tester.pump(const Duration(seconds: 3));
            await tester.pumpAndSettle();
          }
          await probe.setEv(-3);
          probe.swap();
          expect(probe.evIndex, -3);
          await probe.start(selected: probe.inventory.first);
          expect(probe.evIndex, 0);
          await probe.setEv(2);
          probe.stop();
          await probe.start();
          expect(probe.evIndex, 0);
        }
        probe.stop();
        await tester.pump();
      },
    );
  }
}
