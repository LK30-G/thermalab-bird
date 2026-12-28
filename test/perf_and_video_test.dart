import 'dart:async';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/services.dart';
import 'package:flutter_ffi_uvc/flutter_ffi_uvc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:t2s_thermal/app/app_strings.dart';
import 'package:t2s_thermal/capture/capture_service.dart';
import 'package:t2s_thermal/capture/csv_logger.dart';
import 'package:t2s_thermal/overlay/visible_camera.dart';
import 'package:t2s_thermal/probe/probe_controller.dart';
import 'package:t2s_thermal/render/palette.dart';
import 'package:t2s_thermal/t2s/flat_field.dart';
import 'package:t2s_thermal/t2s/shutter_correction.dart';
import 'package:t2s_thermal/t2s/temperature_model.dart';

import 't2s_fixture.dart';

class _InactiveCamera extends VisibleCamera {
  @override
  Future<void> stop() async {}
}

class _Camera implements UvcCamera {
  static const device = UvcUsbDevice(
    deviceId: 1,
    deviceName: 'fake',
    vendorId: 0x1514,
    productId: 1,
    productName: 'DV-DP09',
    manufacturerName: '',
    serialNumber: '',
    hasPermission: true,
  );
  @override
  Stream<UvcDeviceEvent> get deviceEvents => const Stream.empty();
  @override
  Stream<UvcStreamError> get streamErrors => const Stream.empty();
  @override
  bool get isPreviewing => false;
  @override
  int? get openedDeviceId => null;
  @override
  Future<bool> ensureCameraPermission() async => true;
  @override
  Future<void> openUsbDevice(int deviceId) async {}
  @override
  Future<void> closeUsbDevice() async {}
  @override
  Future<void> stopPreview() async {}
  @override
  List<UvcCameraMode> supportedModes() => [
    const UvcCameraMode(
      frameFormat: 3,
      formatName: 'YUYV',
      width: 256,
      height: 196,
      fps: 25,
    ),
  ];
  @override
  Future<UvcPreviewStartResult> startPreview(
    UvcCameraMode mode, {
    UvcPreviewPolicy policy = UvcPreviewPolicy.stableFrames,
    int consecutiveValidFrames = 3,
    Duration timeout = const Duration(seconds: 2),
  }) async => UvcPreviewStartResult(
    mode: mode,
    success: true,
    validFrameCount: 1,
    consecutiveValidFrames: 1,
    errorCount: 0,
    elapsed: Duration.zero,
  );
  @override
  Future<void> setControlAsync(UvcControlId controlId, int value) async {}
  int sequence = 0;
  @override
  UvcRawFrame copyLatestRawFrame() => UvcRawFrame(
    frameFormat: 3,
    width: 256,
    height: 196,
    bytes: buildFrame(shutterRaw: 400, imageValue: 9000 + sequence),
    sequence: ++sequence,
  );
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _VideoService extends CaptureService {
  _VideoService(super.controller, super.csv, super.camera);
  final pixels = Completer<ByteData?>();
  @override
  Future<(ui.Size, String)> prepareVideo() async =>
      (const ui.Size(640, 480), 'test.mp4');
  @override
  Future<ByteData?> videoPixels() => pixels.future;
}

class _ReadFailure implements ui.Image {
  bool released = false;
  @override
  Future<ByteData?> toByteData({
    ui.ImageByteFormat format = ui.ImageByteFormat.rawRgba,
  }) async => throw StateError('readback failed');
  @override
  void dispose() => released = true;
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late ProbeController c;
  var now = DateTime(2026);
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    c = ProbeController(
      camera: _Camera(),
      now: () => now,
      monotonic: () => Duration(milliseconds: now.millisecondsSinceEpoch),
      rawModeDelay: Duration.zero,
      settleDelay: const Duration(milliseconds: 40),
    );
  });
  tearDown(() => c.dispose());

  Future<void> connect(WidgetTester tester) async {
    final opening = c.connect(_Camera.device);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 40));
    await opening;
    // Performance measurements start after the V1 power-on transient.
    now = now.add(const Duration(milliseconds: 1200));
  }

  testWidgets(
    'ten frames reuse the main table until settings or session change',
    (tester) async {
      await connect(tester);
      final first = c.table;
      final snapshot = c.frame!;
      await tester.pump(const Duration(milliseconds: 360));
      expect(c.framesReceived, 10);
      expect(c.tableBuildCount, 1);
      expect(c.table, same(first));
      expect(snapshot.counts.first, 9000);
      expect(c.frame!.counts.first, 9009);
      c.settings = c.settings.copyWith(userOffset: 1);
      await tester.pump(const Duration(milliseconds: 40));
      expect(c.tableBuildCount, 2);
      expect(c.table, isNot(same(first)));
      await c.disconnect();
      await connect(tester);
      expect(c.tableBuildCount, 3);
      await c.disconnect();
    },
  );

  test(
    'shutter and in-place shading match independently allocated outputs',
    () {
      final reference = Uint16List(256)..fillRange(0, 256, 9000);
      reference[4] = 0;
      final correction = ShutterCorrection.fromFrames([reference], 16, 16);
      final field = FlatField.fromCoefficients(16, 16, [
        0,
        5,
        -3,
        ...List.filled(12, 0.0),
      ])!;
      final raw = Uint16List.fromList(List.generate(256, (i) => 8000 + i));
      final expected = field.apply(correction.apply(raw));
      final buf = Uint16List(256);
      expect(correction.apply(raw, out: buf), same(buf));
      expect(field.apply(buf, out: buf), same(buf));
      expect(buf, expected);
      expect(correction.apply(raw, out: Uint16List(1)), correction.apply(raw));
      expect(field.apply(raw, out: Uint16List(1)), field.apply(raw));
    },
  );

  testWidgets(
    'flat-field samples remain independent of both correction passes',
    (tester) async {
      await connect(tester);
      // Enter collection without a physical shutter, then supply a V2 reference.
      final result = c.calibrateFlatField();
      c.settings = c.settings.copyWith(revision: HardwareRevision.v2);
      c.anchorToModel = false;
      c.correction = ShutterCorrection.fromFrames([c.frame!.counts], 256, 192);
      c.flatField = FlatField.fromCoefficients(256, 192, [
        0,
        20,
        ...List.filled(13, 0.0),
      ]);
      await tester.pump(const Duration(milliseconds: 40));
      final scratch = c.processedCounts;
      expect(scratch!.first, isNot(c.frame!.counts.first));
      await tester.pump(const Duration(milliseconds: 960));
      expect(await result, startsWith('Lens shading corrected'));
      expect(identical(c.processedCounts, scratch), isTrue);
      expect(c.flatField!.coefficients.first, closeTo(9013, .01));
      expect(c.flatField!.maxOffset, lessThan(.01));
      await c.disconnect();
    },
  );

  test(
    'hot interactions invalidate overlays while theme changes rebuild the app',
    () async {
      int overlays = 0, pages = 0, themes = 0;
      c.overlayTick.addListener(() => overlays++);
      c.appThemeTick.addListener(() => themes++);
      c.addListener(() => pages++);
      c.setZoomFactor(2);
      c.moveMeasurePoint(MeasurePoint(1, 0, 0), 10, 15);
      await c.setLayout(
        c.layout.copyWith(clockPos: const Offset(.2, .4)),
        persist: false,
        dragOnly: true,
      );
      await c.setDualGuidePos(const Offset(.2, .4), persist: false);
      expect((overlays, pages, themes), (4, 0, 0));
      await c.setDualGuidePos(c.dualGuidePos);
      await c.setLayout(c.layout);
      expect(pages, 2);
      c.log('diagnostics');
      await c.setPalette(Palette.all.last);
      expect(themes, 0);
      await c.setAppLanguage(AppLanguage.zh);
      await c.applySetting('nightUi', true);
      expect(themes, 2);
      expect(c.appThemeTick.value, (AppLanguage.zh, true, c.themeColor));
    },
  );

  test('25 Hz delivers 15 frames per second without a catch-up burst', () {
    final cadence = VideoCadence();
    for (int i = 0; i < 60; i++) {
      expect(
        List.generate(25, (_) => cadence.take(40000)).where((v) => v).length,
        15,
      );
    }
    expect(cadence.take(5000000), isTrue);
    expect(cadence.take(0), isFalse);
  });

  test('video readback failure releases image', () async {
    final image = _ReadFailure();
    await expectLater(readVideoFrame(image), throwsStateError);
    expect(image.released, isTrue);
  });

  group('recording lifecycle', () {
    const channel = MethodChannel('t2s_thermal/video');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    late _VideoService service;
    late List<String> calls;
    late Completer<void> start;
    late Completer<void> stop;
    bool disposed = false;
    void setupRecording() {
      disposed = false;
      calls = [];
      start = Completer<void>();
      stop = Completer<void>();
      service = _VideoService(c, CsvLogger(c), _InactiveCamera());
      messenger.setMockMethodCallHandler(channel, (call) async {
        calls.add(call.method);
        if (call.method == 'start') await start.future;
        if (call.method == 'stop') await stop.future;
        return null;
      });
    }

    tearDown(() {
      if (!disposed) service.dispose();
      service.csv.dispose();
      service.camera.dispose();
      messenger.setMockMethodCallHandler(channel, null);
    });

    testWidgets('double start and restart during stop are rejected', (
      tester,
    ) async {
      setupRecording();
      final opening = service.startRecording();
      expect(await service.startRecording(), isNotNull);
      start.complete();
      expect(await opening, isNull);
      expect(service.needsThermalFrames, isTrue);
      final stopping = service.stopRecording();
      expect(service.needsThermalFrames, isFalse);
      expect(await service.startRecording(), isNotNull);
      stop.complete();
      await stopping;
      expect(calls, ['start', 'stop']);
    });

    testWidgets('dispose closes late start without ticking', (tester) async {
      setupRecording();
      final opening = service.startRecording();
      await tester.pump();
      expect(calls, ['start']);
      service.dispose();
      disposed = true;
      start.complete();
      stop.complete();
      await opening;
      await tester.pump(const Duration(seconds: 2));
      expect(calls, ['start', 'stop']);
      expect(service.recording, isFalse);
    });

    testWidgets('late readback never reaches next clip', (tester) async {
      setupRecording();
      start.complete();
      stop.complete();
      await service.startRecording();
      final old = service.sendVideoFrame();
      await service.stopRecording();
      await service.startRecording();
      service.pixels.complete(ByteData(4));
      await old;
      expect(calls, ['start', 'stop', 'start']);
      await service.sendVideoFrame();
      await service.stopRecording();
      expect(calls, ['start', 'stop', 'start', 'frame', 'stop']);
    });
  });

  for (final code in ['no_frames', 'video']) {
    testWidgets('video stop maps $code before gallery export', (tester) async {
      final messenger = tester.binding.defaultBinaryMessenger;
      const channel = MethodChannel('t2s_thermal/video');
      final calls = <String>[];
      messenger.setMockMethodCallHandler(channel, (call) async {
        calls.add(call.method);
        if (call.method == 'start') return null;
        throw PlatformException(
          code: code,
          message: code == 'no_frames'
              ? 'No frames were recorded'
              : 'encoder failed',
        );
      });
      final csv = CsvLogger(c);
      final camera = _InactiveCamera();
      final service = _VideoService(c, csv, camera);
      try {
        await tester.pump();
        expect(await service.startRecording(), isNull);
        expect(
          await service.stopRecording(),
          code == 'no_frames'
              ? 'Recording produced no file'
              : 'Saving the video failed: encoder failed',
        );
        expect(calls, ['start', 'stop']);
      } finally {
        service.dispose();
        csv.dispose();
        camera.dispose();
        messenger.setMockMethodCallHandler(channel, null);
      }
    });
  }
}
