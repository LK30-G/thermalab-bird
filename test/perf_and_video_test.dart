import 'dart:typed_data';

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
  void setControl(UvcControlId controlId, int value) {}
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

// Bypass only the gallery permission and file creation steps of startRecording.
class _Recording extends CaptureService {
  _Recording(super.controller, super.csv, super.camera);
  @override
  bool recording = true;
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
      expect(c.appThemeTick.value, (AppLanguage.zh, true));
    },
  );

  for (final code in ['no_frames', 'video']) {
    testWidgets('video stop maps $code before gallery export', (tester) async {
      final messenger = tester.binding.defaultBinaryMessenger;
      const channel = MethodChannel('t2s_thermal/video');
      final calls = <String>[];
      messenger.setMockMethodCallHandler(channel, (call) async {
        calls.add(call.method);
        throw PlatformException(
          code: code,
          message: code == 'no_frames'
              ? 'No frames were recorded'
              : 'encoder failed',
        );
      });
      final csv = CsvLogger(c);
      final camera = _InactiveCamera();
      final service = _Recording(c, csv, camera);
      try {
        await tester.pump();
        expect(
          await service.stopRecording(),
          code == 'no_frames'
              ? 'Recording produced no file'
              : 'Saving the video failed: encoder failed',
        );
        expect(calls, ['stop']);
      } finally {
        service.recording = false;
        service.dispose();
        csv.dispose();
        camera.dispose();
        messenger.setMockMethodCallHandler(channel, null);
      }
    });
  }
}
