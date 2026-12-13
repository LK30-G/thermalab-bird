import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:t2s_thermal/app/rear_probe.dart';
import 'package:t2s_thermal/probe/probe_controller.dart';

class _Probe implements ProbeController {
  bool granted = true;
  @override
  Future<bool> ensureCameraPermission() async => granted;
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
  test('only offer supported fixed ratios', () {
    expect(probeZoomSteps(1), [1]);
    expect(probeZoomSteps(9.99), [1, 3]);
    expect(probeZoomSteps(30), [1, 3, 10]);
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
      expect(find.text('Cancel'), findsOneWidget);
      expect(find.byIcon(Icons.info_outline), findsOneWidget);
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
      await tester.tap(find.byIcon(Icons.info_outline));
      await tester.pumpAndSettle();
      await tester.tap(find.textContaining('0 / 7').first);
      await tester.pumpAndSettle();
      expect(probe.running, isFalse);
      expect(probe.error, contains('lens failed'));
      expect(probe.buildReport(uiTurns: 0), contains('lens failed'));
      await tester.tap(find.byIcon(Icons.info_outline));
      await tester.pumpAndSettle();
      expect(find.text('复制诊断记录'), findsOneWidget);
      expect(find.text('尝试 480p / 15'), findsOneWidget);
      Navigator.of(tester.element(find.byType(SimpleDialog))).pop();
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Dismiss'));
      await tester.pump();
      expect(probe.error, isNull);
      expect(find.byIcon(Icons.info_outline), findsNothing);
      expect(find.text('P9'), findsNothing);
    },
  );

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
      await tester.tap(find.text('3×系统'));
      await tester.pump();
      expect(calls, contains('zoom'));
      c.framesReceived++;
      c.frameTick.value++;
      await tester.pump(const Duration(seconds: 1));
      await tester.pump();
      expect(find.textContaining('并行'), findsOneWidget);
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
      await tester.tap(find.byIcon(Icons.swap_horiz));
      await tester.pump();
      expect(probe.rearMain, isFalse);
      expect(calls.where((s) => s == 'start'), hasLength(1));
      await tester.tap(find.byKey(const ValueKey('dual-camera-close')));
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
