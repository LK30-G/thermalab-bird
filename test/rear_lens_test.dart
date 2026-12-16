import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:t2s_thermal/app/rear_lens.dart';
import 'package:t2s_thermal/app/rear_probe.dart';
import 'package:t2s_thermal/probe/probe_controller.dart';

const _base = {'id': 'back', 'logical': true};
const _main = {
  'id': 'back',
  'physical': 'wide',
  'fixedMm': 6.0,
  'sensorWidth': 8,
  'sensorHeight': 6,
  'standard': true,
};
const _near = {
  'id': 'back',
  'physical': 'near',
  'fixedMm': 8.7,
  'sensorWidth': 4,
  'sensorHeight': 3,
  'standard': true,
};
const _far = {
  'id': 'periscope',
  'logical': false,
  'fixedMm': 29.7,
  'sensorWidth': 4,
  'sensorHeight': 3,
  'standard': true,
};
const _devices = [_base, _main, _near, _far];
const _wideFrame = {
  'openedId': 'back',
  'active': 'wide',
  'mm': 6.0,
  'requestZoom': 1,
};
const _oneSecond = Duration(seconds: 1);

class _Thermal implements ProbeController {
  @override
  Future<bool> ensureCameraPermission() async => true;
  @override
  final frameTick = ValueNotifier<int>(0);
  @override
  int framesReceived = 0;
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

class _Camera {
  static const channel = MethodChannel('bird/rear');
  final thermal = _Thermal();
  late final probe = RearProbeController(controller: thermal);
  final starts = <RearProbeData>[];
  final zooms = <int>[];
  RearProbeData result = _wideFrame;
  int max = 8, count = 0;
  bool failPin = false, stalled = false, rejectStandalone = false;
  List<RearProbeData> devices = _devices;
  Completer<Object?>? pending;

  Future<void> open(WidgetTester tester) async {
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (call) async {
      switch (call.method) {
        case 'list':
          return devices;
        case 'start':
          starts.add(call.arguments as RearProbeData);
          if (call.arguments['trial'] == true &&
              (failPin ||
                  (rejectStandalone && call.arguments['physical'] == null))) {
            throw PlatformException(code: 'camera', message: 'pin rejected');
          }
          count = 0;
          return {
            'texture': starts.length,
            'width': 1280,
            'height': 720,
            'turns': 1,
            'max': call.arguments['trial'] == true ? 1 : max,
            'mode': '系统',
          };
        case 'zoom':
          zooms.add(call.arguments as int);
          return null;
        case 'stats':
          if (pending != null) return pending!.future;
          if (!stalled) count++;
          thermal.framesReceived++;
          thermal.frameTick.value++;
          return {
            'openedId': starts.last['id'],
            ...result,
            'frames': count,
            'consumed': count,
          };
        default:
          return null;
      }
    });
    addTearDown(() {
      probe.dispose();
      messenger.setMockMethodCallHandler(channel, null);
    });
    await probe.start();
    await tester.pump(_oneSecond);
  }
}

void main() {
  test('uses field of view, ignores unlisted sizes and unrelated children', () {
    final catalog = RearLensCatalog(_base, [
      ..._devices,
      {..._near, 'standard': false},
      {..._far, 'sensorWidth': 0},
      {..._near, 'id': 'other'},
      {..._near, 'fixedMm': null},
    ], 8);
    expect(catalog.candidates(3), isEmpty);
    catalog.observeBase({..._wideFrame, 'requestZoom': 3});
    expect(catalog.candidates(3), isEmpty);
    catalog.observeBase(_wideFrame);
    expect(catalog.candidates(3), [_near]);
    expect(catalog.candidates(10), [_far]);
    expect(catalog.candidates(6), isEmpty);
    expect(catalog.relativeZoom(_far), closeTo(9.9, .01));
  });

  test(
    'missing active ID may seed a unique trial but never proves automatic switching',
    () {
      const baseline = {'requestZoom': 1, 'mm': 6.0};
      final catalog = RearLensCatalog(_base, _devices, 10)
        ..observeBase(baseline);
      expect(catalog.candidates(3), [_near]);
      expect(
        catalog.classify(3, null, {'requestZoom': 3, 'mm': 8.7}),
        RearZoomStatus.unknown,
      );
      final ambiguous = RearLensCatalog(_base, [
        ..._devices,
        {..._main, 'physical': 'other'},
      ], 10)..observeBase(baseline);
      expect(ambiguous.candidates(3), isEmpty);
    },
  );

  test('only a targeted live result identifies the requested hardware', () {
    final catalog = RearLensCatalog(_base, _devices, 10)
      ..observeBase(_wideFrame);
    const nearFrame = {'requestZoom': 3, 'active': 'near', 'mm': 8.7};
    expect(catalog.classify(3, null, nearFrame), RearZoomStatus.auto);
    expect(
      catalog.classify(3, null, {...nearFrame, 'active': 'other'}),
      RearZoomStatus.unknown,
    );
    expect(
      catalog.classify(3, null, {...nearFrame, 'mm': 6.0}),
      RearZoomStatus.unknown,
    );
    expect(
      catalog.classify(3, null, {..._wideFrame, 'requestZoom': 3}),
      RearZoomStatus.digital,
    );
    expect(catalog.classify(3, null, _wideFrame), RearZoomStatus.unknown);
    expect(
      catalog.classify(3, _near, {...nearFrame, 'requestZoom': 1}),
      RearZoomStatus.unknown,
    );
    expect(
      catalog.classify(3, _near, {..._wideFrame, 'boundMm': 8.7}),
      RearZoomStatus.physical,
    );
    expect(catalog.classify(10, _far, _wideFrame), RearZoomStatus.unknown);
    expect(
      catalog.classify(10, _far, {
        'openedId': 'wrong',
        'requestZoom': 1,
        'mm': 29.7,
      }),
      RearZoomStatus.unknown,
    );
    expect(
      catalog.classify(10, _far, {
        'openedId': 'periscope',
        'requestZoom': 1,
        'mm': 29.7,
      }),
      RearZoomStatus.physical,
    );
  });

  testWidgets(
    'user trials promote 3x and 10x separately; returning to 1x keeps thermal live',
    (tester) async {
      final camera = _Camera();
      final probe = camera.probe;
      await camera.open(tester);
      expect(probe.zoomSteps, [1, 3, 6, 8]);
      await probe.setZoom(3);
      expect(camera.zooms, [3]);
      expect(camera.starts, hasLength(1));
      await probe.tryLens(3);
      expect(camera.starts.last['physical'], 'near');
      expect(camera.starts.last['zoom'], 1);
      expect(probe.zoomMode, 'Unverified');
      camera.result = {..._wideFrame, 'boundMm': 8.7};
      await tester.pump(_oneSecond);
      expect(probe.zoomMode, 'Unverified');
      await tester.pump(_oneSecond);
      expect(probe.zoomMode, 'Physical');
      await probe.setZoom(1);
      expect(camera.starts.last['id'], 'back');
      expect(camera.starts.last['physical'], isNull);
      await probe.setZoom(3);
      expect(camera.starts.last['physical'], 'near');
      await probe.tryLens(10);
      expect(camera.starts.last['id'], 'periscope');
      expect(camera.starts.last['zoom'], 1);
      camera.result = {'requestZoom': 1, 'mm': 29.7};
      await tester.pump(_oneSecond);
      expect(probe.zoomMode, 'Unverified');
      await tester.pump(_oneSecond);
      expect(probe.zoomMode, 'Physical');
      await probe.setZoom(1);
      camera.result = _wideFrame;
      await tester.pump(_oneSecond);
      expect(probe.zoomSteps, [1, 3, 6, 10]);
      expect(probe.rearMain, isTrue);
      expect(camera.thermal.streaming, isTrue);
      final report = probe.buildReport(uiTurns: 0);
      expect(report, contains('3x: Physical back/near'));
      expect(report, contains('10x: Physical periscope/auto'));
      await probe.start();
      expect(probe.zoomSteps, [1, 3, 6, 8]);
      await probe.setZoom(3);
      expect(camera.zooms, [3, 3]);
    },
  );

  testWidgets(
    'rejected pin tries supported base zoom; unsupported 10x returns to 1x',
    (tester) async {
      final camera = _Camera()..failPin = true;
      final probe = camera.probe;
      await camera.open(tester);
      await probe.tryLens(3);
      await tester.pump();
      expect(camera.starts.last['zoom'], 3);
      camera.result = {..._wideFrame, 'requestZoom': 3};
      await tester.pump(_oneSecond);
      expect(probe.zoomMode, 'Digital');
      expect(probe.buildReport(uiTurns: 0), contains('pin rejected'));
      await probe.tryLens(10);
      await tester.pump();
      expect(camera.starts.last['zoom'], 1);
      expect(probe.zoom, 1);
      expect(probe.buildReport(uiTurns: 0), contains('10x: Unavailable'));
      expect(camera.starts, hasLength(5));
    },
  );

  testWidgets(
    'a frozen physical texture drops its verified badge and recovers',
    (tester) async {
      final camera = _Camera();
      final probe = camera.probe;
      await camera.open(tester);
      await probe.tryLens(10);
      camera.result = {'requestZoom': 1, 'mm': 29.7};
      await tester.pump(_oneSecond);
      expect(probe.zoomMode, 'Unverified');
      await tester.pump(_oneSecond);
      expect(probe.zoomMode, 'Physical');
      camera.stalled = true;
      await tester.pump(_oneSecond);
      expect(probe.zoomMode, 'Unverified');
      await tester.pump(_oneSecond);
      await tester.pump(_oneSecond);
      expect(probe.zoom, 1);
      expect(camera.starts.last['id'], 'back');
      expect(probe.zoomSteps, isNot(contains(10)));
    },
  );

  testWidgets(
    'a second public route may bind the same camera, never a guessed ID',
    (tester) async {
      final camera = _Camera()
        ..rejectStandalone = true
        ..devices = [
          ..._devices,
          {..._far, 'id': 'back', 'physical': 'periscope'},
        ];
      final probe = camera.probe;
      await camera.open(tester);
      await probe.tryLens(10);
      await tester.pump();
      expect(camera.starts.map((s) => s['id']), ['back', 'periscope', 'back']);
      expect(camera.starts.last['physical'], 'periscope');
      camera.result = {..._wideFrame, 'boundMm': 29.7};
      await tester.pump(_oneSecond);
      await tester.pump(_oneSecond);
      expect(probe.zoomMode, 'Physical');
      await probe.changeResolution();
      expect(camera.starts.last['low'], isTrue);
      expect(camera.starts.last['physical'], 'periscope');
      expect(probe.zoom, 10);
      expect(probe.zoomMode, 'Unverified');
    },
  );

  testWidgets(
    'no public route leaves 1x available and reports each tier honestly',
    (tester) async {
      final camera = _Camera()..devices = [_base, _main];
      final probe = camera.probe;
      await camera.open(tester);
      expect(probe.canTest(10), isFalse);
      expect(probe.canTest(3), isTrue);
      await probe.tryLens(10);
      expect(probe.zoom, 1);
      expect(probe.buildReport(uiTurns: 0), contains('10x: Unavailable'));
      await probe.tryLens(3);
      camera.result = {'requestZoom': 3, 'mm': 6.0};
      await tester.pump(_oneSecond);
      expect(probe.zoomMode, 'Unverified');
      camera.result = {..._wideFrame, 'requestZoom': 3};
      await tester.pump(_oneSecond);
      expect(probe.zoomMode, 'Digital');
      expect(camera.starts, hasLength(1));
      expect(camera.zooms, [3]);
    },
  );

  testWidgets('first-frame timeout returns to 1x and never loops', (
    tester,
  ) async {
    final camera = _Camera();
    final probe = camera.probe;
    await camera.open(tester);
    camera.stalled = true;
    await probe.tryLens(10);
    await tester.pump(const Duration(seconds: 9));
    await tester.pump();
    expect(probe.zoom, 1);
    expect(camera.starts, hasLength(3));
    await tester.pump(const Duration(seconds: 9));
    expect(probe.running, isFalse);
    expect(camera.starts, hasLength(3));
  });

  testWidgets('paused sessions ignore late trial evidence without reopening', (
    tester,
  ) async {
    final camera = _Camera();
    final probe = camera.probe;
    await camera.open(tester);
    camera.pending = Completer<Object?>();
    await probe.tryLens(3);
    await tester.pump(_oneSecond);
    probe.handleLifecycleState(AppLifecycleState.paused);
    camera.pending!.complete({
      'frames': 90,
      'consumed': 90,
      'requestZoom': 1,
      'boundMm': 8.7,
    });
    await tester.pump(const Duration(seconds: 10));
    expect(camera.starts, hasLength(2));
    expect(probe.running, isFalse);
    expect(probe.buildReport(uiTurns: 0), isNot(contains('3x: Physical')));
  });
}
