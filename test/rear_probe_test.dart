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
    'permission, swap without restarting, zoom and background release',
    (tester) async {
      final c = _Probe()..granted = false;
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
            'turns': 1,
            'max': 5.0,
            'mode': '系统',
          },
          'stats' => {'frames': 30, 'consumed': 28},
          _ => null,
        };
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: RearProbeView(
              controller: c,
              controls: true,
              turns: 3,
              thermal: const Text('T2'),
            ),
          ),
        ),
      );
      await tester.tap(find.text('P9'));
      await tester.pump();
      expect(calls, isNot(contains('start')));
      c.granted = true;
      await tester.tap(find.text('P9'));
      await tester.pump();
      expect(find.byType(Texture), findsOneWidget);
      expect(find.text('10×系统'), findsNothing);
      await tester.tap(find.text('3×系统'));
      await tester.pump();
      expect(calls, contains('zoom'));
      c.framesReceived++;
      c.frameTick.value++;
      await tester.pump(const Duration(seconds: 1));
      await tester.pump();
      expect(find.textContaining('并行'), findsOneWidget);
      final before = tester.getSize(find.byType(Texture));
      await tester.tap(find.byIcon(Icons.swap_horiz));
      await tester.pump();
      expect(
        tester.getSize(find.byType(Texture)).width,
        lessThan(before.width),
      );
      expect(calls.where((s) => s == 'start'), hasLength(1));
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      await tester.pump();
      expect(calls.last, 'stop');
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pump();
      expect(find.byType(Texture), findsNothing);
    },
  );
}
