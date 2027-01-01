import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/services.dart' show PlatformException;
import 'package:flutter_ffi_uvc/flutter_ffi_uvc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:t2s_thermal/capture/raw_capture.dart';
import 'package:t2s_thermal/probe/probe_controller.dart';
import 'package:t2s_thermal/render/thermal_enhance.dart';
import 'package:t2s_thermal/t2s/t2s_commands.dart';
import 'package:t2s_thermal/t2s/t2s_frame.dart';
import 'package:t2s_thermal/t2s/temperature_model.dart';

import 't2s_fixture.dart';

Duration ms(int n) => Duration(milliseconds: n);

UvcUsbDevice device(int id, {bool v1 = false, bool authorized = true}) =>
    UvcUsbDevice(
      deviceId: id,
      deviceName: 'test$id',
      vendorId: 0x1514,
      productId: 1,
      productName: v1 ? 'DV-DP09' : 'test',
      manufacturerName: '',
      serialNumber: '',
      hasPermission: authorized,
    );

class _LegacyCamera implements UvcCamera {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Camera implements UvcCamera, UvcUsbReset {
  final events = StreamController<UvcDeviceEvent>.broadcast(sync: true);
  final usb = <String>[];
  List<UvcUsbDevice> bus = [device(1, v1: true)];
  bool cameraGranted = true;
  Object? openError;
  int failedStarts = 0;
  int resets = 0;
  Completer<void>? resetGate;
  void Function()? onReset;
  bool resetResult = true;

  @override
  Future<bool> resetUsbDevice(int deviceId) async {
    usb.add('reset $deviceId');
    resets++;
    await resetGate?.future;
    onReset?.call();
    return resetResult;
  }

  final errors = StreamController<UvcStreamError>.broadcast(sync: true);
  final commands = <int>[];
  int opens = 0;
  int scans = 0;
  int emptyScans = 0;
  bool failOpen = false;
  bool failRaw = false;
  Completer<void>? controlGate;
  UvcRawFrame? raw;
  Completer<void>? openGate;
  Completer<void>? previewGate;
  Completer<void>? stopGate;
  Completer<void>? closeGate;
  bool disposed = false;
  int polls = 0;
  @override
  Future<void> dispose() async {
    await stopGate?.future;
    await closeGate?.future;
    disposed = true;
  }
  Completer<void>? listGate;
  @override
  Stream<UvcDeviceEvent> get deviceEvents => events.stream;
  @override
  Stream<UvcStreamError> get streamErrors => errors.stream;
  @override
  bool isPreviewing = false;
  @override
  int? openedDeviceId;
  @override
  Future<List<UvcUsbDevice>> listUsbDevices() async {
    if (++scans <= emptyScans) return [];
    await listGate?.future;
    return bus;
  }

  @override
  Future<bool> ensureCameraPermission() async => cameraGranted;
  @override
  Future<void> openUsbDevice(int deviceId) async {
    opens++;
    usb.add('open $deviceId');
    if (openError != null) throw openError!;
    if (failOpen) throw StateError("not ready");
    await openGate?.future;
    openedDeviceId = deviceId;
  }

  @override
  Future<void> closeUsbDevice() async {
    await closeGate?.future;
    usb.add('close');
    openedDeviceId = null;
    isPreviewing = false;
  }
  @override
  Future<void> stopPreview() async {
    await stopGate?.future;
    usb.add('stop');
    isPreviewing = false;
  }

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
  }) async {
    await previewGate?.future;
    usb.add('start');
    isPreviewing = failedStarts == 0;
    if (failedStarts > 0) failedStarts--;
    return UvcPreviewStartResult(
      mode: mode,
      success: isPreviewing,
      validFrameCount: isPreviewing ? 1 : 0,
      consecutiveValidFrames: 1,
      errorCount: 0,
      elapsed: Duration.zero,
    );
  }

  @override
  UvcRawFrame? copyLatestRawFrame() {
    polls++;
    return raw;
  }
  void publish(int seq, {bool bad = false}) {
    raw = UvcRawFrame(
      frameFormat: 3,
      width: 256,
      height: 196,
      bytes: bad ? Uint8List(2) : buildFrame(),
      sequence: seq,
    );
  }

  void publishT2(int seq, int count, {int fpa = 10040, int shutter = 2866}) {
    final bytes = buildFrame(
      imageValue: count,
      fpaRaw: fpa,
      shutterRaw: shutter,
      cal00: 6000,
      cal01: 0.2347,
      cal02: 31.179,
      cal04: 0.0082,
      cal05: 0.675,
    );
    // Small hot target and one outlier: neither should move the background.
    final words = ByteData.sublistView(bytes);
    words.setUint16(0, 16000, Endian.little);
    words.setUint16(2, count + 50, Endian.little);
    raw = UvcRawFrame(
      frameFormat: 3,
      width: 256,
      height: 196,
      bytes: bytes,
      sequence: seq,
    );
  }

  @override
  Future<void> setControlAsync(UvcControlId controlId, int value) async {
    commands.add(value);
    await controlGate?.future;
    if (failRaw && value == T2sCommand.rawMode) {
      throw StateError('raw rejected');
    }
  }

  void error(String message) => errors.add(UvcStreamError(message: message));
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late _Camera camera;
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    camera = _Camera();
  });
  tearDown(() async {
    await camera.events.close();
    await camera.errors.close();
  });

  ui.Image newImage() {
    final recorder = ui.PictureRecorder();
    ui.Canvas(recorder).drawColor(const ui.Color(0xff000000), ui.BlendMode.src);
    final picture = recorder.endRecording();
    final image = picture.toImageSync(1, 1);
    picture.dispose();
    return image;
  }

  ProbeController controller(
    WidgetTester tester, {
    _Camera? replacement,
    bool failShutter = false,
    Future<ui.Image> Function()? decode,
  }) => ProbeController(
    camera: camera,
    cameraFactory: () =>
        replacement ?? (throw StateError("unexpected replacement")),
    now: tester.binding.clock.now,
    monotonic: () => ms(tester.binding.clock.now().millisecondsSinceEpoch),
    decodePixels: (_, _, _) async =>
        decode == null ? newImage() : await decode(),
    rawModeDelay: ms(100),
    settleDelay: ms(100),
    calibrationTimeout: ms(300),
    calibrationPollStep: ms(10),
    shutterKeepAliveDelay: ms(50),
    shutterSettleTimeout: failShutter ? Duration.zero : ms(800),
    shutterCollectTimeout: failShutter ? Duration.zero : ms(500),
  );

  testWidgets('startup retries missing and failed USB, then stops', (tester) async {
    final c = controller(tester);
    addTearDown(c.dispose);
    camera.emptyScans = 1;
    camera.failOpen = true;
    await c.autoConnect();
    await tester.pump(ms(500));
    expect(camera.opens, 1);
    await tester.pump(ms(1000));
    await tester.pump(ms(2000));
    expect(camera.opens, 2);
    expect(camera.scans, 4);
    expect(camera.resets, 1);
    expect(camera.usb, ['open 1', 'close', 'reset 1', 'open 1', 'close']);
    expect(c.logLines.last, contains('USB retry failed'));
  });

  testWidgets('resume coalesces scans and disconnect cancels retry', (tester) async {
    final c = controller(tester);
    addTearDown(c.dispose);
    camera.emptyScans = 9;
    c.setUsbForeground(false);
    await c.autoConnect();
    expect(camera.scans, 0);
    c.setUsbForeground(true);
    c.setUsbForeground(true);
    await tester.pump(ms(350));
    expect(camera.scans, 1);
    await c.disconnect();
    await tester.pump(ms(1500));
    expect(camera.scans, 1);
  });

  testWidgets('invalid persisted data cannot block startup or fixed-scale equalization', (tester) async {
    SharedPreferences.setMockInitialValues({
      'layout':'{','nightUi':42,'enhanceMode':false,
      'calibration.1514:0001..v1.register':'{"userOffset":"bad"}',
      'flatField.1514:0001.':'{"w":-1}',
    });
    final c=controller(tester);
    addTearDown(c.dispose);
    await c.loadPreferences();
    expect(c.nightUi,isFalse);
    await c.setEnhanceMode(EnhanceMode.bird);
    expect(c.plateauHe,isTrue);
    await c.setPlateauHe(false);
    expect(c.plateauHe,isFalse);
    await c.setPlateauHe(true);
    c.fixedScale=true;
    camera.publishT2(1,5530,fpa:9700);
    final opening=c.connect(device(1,v1:true));
    await tester.pump();
    await tester.pump(ms(210));
    await opening;
    expect(c.settings.userOffset,0);
    expect(c.flatField,isNull);
    expect(c.hasDisplayCurve,isFalse);
    await tester.pump(ms(1250));
    camera.publishT2(2,5530,fpa:9700);
    await tester.pump(ms(50));
    expect(c.hasDisplayCurve,isTrue);
    expect(c.scaleHigh,c.fixedMax);
  });

  for (final dedicated in [false, true]) {
    testWidgets('metadata serial prefers dedicated keys ($dedicated)', (tester) async {
      String map(int n) => '{"w":2,"h":2,"c":[$n,0,0,0,0,0,0,0,0,0,0,0,0,0,0]}';
      SharedPreferences.setMockInitialValues({
        'calibration.1514:0001..v1.register': '{"userOffset":1}',
        'flatField.1514:0001.': map(1),
        if (dedicated) 'calibration.1514:0001.ABC.v1.register': '{"userOffset":2}',
        if (dedicated) 'flatField.1514:0001.ABC': map(2),
      });
      final c = controller(tester);
      addTearDown(c.dispose);
      camera.publishT2(1, 5530, fpa: 9700);
      camera.raw!.bytes.setAll((256 * 193 + 32) * 2, 'ABC'.codeUnits);
      final opening = c.connect(device(1, v1: true));
      await tester.pump();
      await tester.pump(ms(210));
      await opening;
      expect(c.resolvedSerial.serial, 'ABC');
      expect(c.settings.userOffset, dedicated ? 2 : 1);
      expect(c.flatField!.coefficients.first, dedicated ? 2 : 1);
    });
  }

  testWidgets('V1 startup discards transition until a fresh settled frame', (tester) async {
    final c = controller(tester);
    addTearDown(c.dispose);
    camera.publishT2(1, 5530, fpa: 9700);
    final opening = c.connect(device(1, v1: true));
    await tester.pump();
    await tester.pump(ms(210));
    await opening;
    camera.publishT2(2, 11000, fpa: 9700);
    await tester.pump(ms(1100));
    expect(c.stats!.centerCount, 5530);
    expect(c.image, isNull);
    await tester.pump(ms(120));
    camera.publishT2(3, 5700, fpa: 9700);
    await tester.pump(ms(40));
    expect(c.stats!.centerCount, 5700);
  });

  testWidgets('cold V1 publishes both phases, preserves RAW and suppresses readings', (
    tester,
  ) async {
    final c = controller(tester);
    addTearDown(c.dispose);
    c.fixedScale = true;
    c.plateauHe = true;
    camera.publishT2(1, 1741);
    final opening = c.connect(device(1, v1: true));
    await tester.pump();
    await tester.pump(ms(80));
    expect(c.coldPreview, isTrue);
    expect(c.frame, isNull);
    camera.publishT2(2, 8077);
    await tester.pump(ms(40));
    expect(c.stats!.centerTemp, isNaN);
    expect(c.temperatureAt(0, 0), isNull);
    expect(c.temperatureGrid(), isNull);
    expect(c.scaleLow, 8192 - 60);
    expect(c.scaleHigh, 8192 + 60);
    expect(c.frame!.counts.first, 16000);
    expect(await c.calibrateFlatField(), 'Cold preview · temperatures paused');
    final good = c.frame;
    final tick = c.frameTick.value;
    expect(c.stats!.centerCount, 8192);
    camera.publishT2(3, 400);
    final original = Uint8List.fromList(camera.raw!.bytes);
    await tester.pump(ms(40));
    expect(c.frame, isNot(same(good)));
    expect(c.frameTick.value, greaterThan(tick));
    expect(c.frame!.counts[100], 400);
    expect(c.frame!.rawBytes, original);
    expect(c.processedCounts![100], 8192);
    expect(c.stats!.centerTemp, isNaN);
    expect(c.framesReceived, 3);
    await tester.pump(ms(50));
    await opening;
    expect(camera.commands, [T2sCommand.rawMode, T2sCommand.shutter]);
    await c.disconnect();
    expect(c.coldPreview, isFalse);
    expect(c.frame, isNull);
    camera.publishT2(1, 5530, fpa: 9700, shutter: 2942);
    final reconnect = c.connect(device(1, v1: true));
    await tester.pump();
    await tester.pump(ms(210));
    await reconnect;
    expect(c.coldPreview, isFalse);
    expect(c.temperatureAt(0, 0), isNotNull);
    expect(c.temperatureGrid(), isNotNull);
    expect(c.scaleLow, c.fixedMin);
    expect(c.scaleHigh, c.fixedMax);
  });

  testWidgets('cold metering smooths span and retires stale high references', (
    tester,
  ) async {
    final c = controller(tester)..autoShutter = false;
    addTearDown(c.dispose);
    void publish(int seq, int span) {
      camera.publishT2(seq, 9000);
      final words = ByteData.sublistView(camera.raw!.bytes);
      for (int i = 0; i < 1000; i++) {
        words.setUint16(2 * i, 9000 + span, Endian.little);
      }
    }

    publish(1, 400);
    final opening = c.connect(device(1, v1: true));
    await tester.pump();
    await tester.pump(ms(210));
    await opening;
    expect(c.scaleHigh - c.scaleLow, 400);
    publish(2, 800);
    await tester.pump(ms(40));
    expect(c.scaleHigh - c.scaleLow, 424);
    await tester.pump(ms(480));
    camera.publishT2(3, 1500);
    await tester.pump(ms(40));
    expect(c.frame!.counts[2000], 9000);
    publish(4, 800);
    await tester.pump(ms(40));
    expect(c.scaleHigh - c.scaleLow, 800);
    c.updateLifecycle(ui.AppLifecycleState.paused, active: false);
    camera.publishT2(5, 1500);
    c.updateLifecycle(ui.AppLifecycleState.resumed, active: false);
    await tester.pump(ms(40));
    expect(c.frame!.counts[2000], 9000);
    expect(c.coldPreview, isTrue);
  });

  test('both RAW formats preserve every byte of a recovered low frame', () async {
    final dir = await Directory.systemTemp.createTemp('cold-raw');
    final raw = RawCapture(directory: () async => dir);
    final c = ProbeController(
      camera: camera,
      rawCapture: raw,
      rawModeDelay: Duration.zero,
      settleDelay: ms(80),
      decodePixels: (_, _, _) async => newImage(),
    )..autoShutter = false;
    try {
      camera.publishT2(1, 9300);
      await c.connect(device(1, v1: true));
      for (final sequence in [false, true]) {
        expect(c.startRaw(sequence: sequence), isTrue);
        final received = c.framesReceived;
        camera.publishT2(sequence ? 3 : 2, sequence ? 1600 : 1500);
        final original = Uint8List.fromList(camera.raw!.bytes);
        while (c.framesReceived == received && raw.accepting) {
          await Future<void>.delayed(ms(10));
        }
        await raw.stop();
        expect(c.coldPreview, isTrue);
        expect(c.processedCounts![100], 8192);
        expect(c.frame!.rawBytes, original);
        final frames = await RawCapture.read(File(raw.last!.path));
        expect(frames.single.bytes, original);
      }
    } finally {
      await c.disconnect();
      c.dispose();
      await raw.stop();
      await dir.delete(recursive: true);
    }
  });

  testWidgets('same VID/PID on V2 does not engage the cold guard', (
    tester,
  ) async {
    final c = controller(tester);
    // V2 encodes its shutter register differently from DV-DP09.
    camera.publishT2(1, 1741, shutter: 400);
    final opening = c.connect(device(1));
    await tester.pump();
    await tester.pump(ms(120));
    expect(c.settings.revision, HardwareRevision.v2);
    expect(c.coldPreview, isFalse);
    await c.disconnect();
    await tester.pump(ms(100));
    await opening;
    c.dispose();
  });

  for (final preview in [false, true]) {
    testWidgets(
      'late ${preview ? "preview" : "open"} cannot close replacement',
      (tester) async {
        final c = controller(tester);
        final gate = Completer<void>();
        if (preview) {
          camera.previewGate = gate;
        } else {
          camera.openGate = gate;
        }
        final first = c.connect(device(1));
        await tester.pump();
        expect(camera.opens, 1);
        await c.disconnect();
        final second = c.connect(device(2));
        await tester.pump();
        expect(c.busy, isTrue);
        expect(camera.opens, 1);
        gate.complete();
        await tester.pump();
        await first;
        expect(camera.openedDeviceId, 2);
        expect(camera.isPreviewing, isTrue);
        expect(c.busy, isTrue);
        await c.disconnect();
        await tester.pump(ms(110));
        await second;
        c.dispose();
      },
    );
  }

  for (final cut in [60, 160]) {
    testWidgets('switch device at ${cut}ms isolates raw and settle tails', (
      tester,
    ) async {
      final c = controller(tester);
      final a = c.connect(device(1));
      await tester.pump();
      await tester.pump(ms(cut));
      expect(c.streaming, isTrue);
      await c.disconnect();
      camera.commands.clear();
      final b = c.connect(device(2));
      await tester.pump();
      c.frame = T2sFrame.decode(buildFrame(), 256, 196);
      await tester.pump(ms(50));
      await a;
      expect(c.device?.deviceId, 2);
      expect(c.busy, isTrue);
      expect(c.calibrationPending, isTrue);
      expect(camera.commands, isEmpty);
      await c.disconnect();
      await tester.pump(ms(100));
      await b;
      c.dispose();
    });
  }

  testWidgets('old shutter keepalive stops across immediate recalibration', (
    tester,
  ) async {
    final c = controller(tester);
    Future<void> start(int id) async {
      unawaited(c.connect(device(id)));
      await tester.pump();
      await tester.pump(ms(110));
      c.frame = T2sFrame.decode(buildFrame(), 256, 196);
    }

    await start(1);
    final first = c.runShutterCorrection();
    expect(await c.calibrateFlatField(), 'Camera is busy');
    await tester.pump(ms(20));
    await c.disconnect();
    expect(c.busy, isFalse);
    expect(c.status, 'Not connected');
    camera.commands.clear();
    await start(2);
    expect(camera.commands, [T2sCommand.rawMode]);
    final second = c.runShutterCorrection();
    await tester.pump(ms(60));
    await first;
    expect(c.busy, isTrue);
    expect(camera.commands, [
      T2sCommand.rawMode,
      T2sCommand.shutter,
      T2sCommand.shutter,
    ]);
    await c.disconnect();
    await tester.pump(ms(300));
    await second;
    expect(c.status, 'Not connected');
    expect(c.busy, isFalse);
    expect(camera.commands.length, 3);
    c.dispose();
  });

  testWidgets('disconnect during flat field collection preserves status', (
    tester,
  ) async {
    final c = controller(tester);
    final opening = c.connect(device(1, v1: true));
    await tester.pump();
    await tester.pump(ms(110));
    c.frame = T2sFrame.decode(buildFrame(), 256, 196);
    expect(c.settings.revision, HardwareRevision.v1);
    final measuring = c.calibrateFlatField();
    expect(c.busy, isTrue);
    await c.disconnect();
    await tester.pump(ms(120));
    expect(await measuring, 'Camera disconnected');
    await opening;
    expect(c.status, 'Not connected');
    c.dispose();
  });

  testWidgets('dispose during connect, device refresh and teardown', (
    tester,
  ) async {
    final c = controller(tester);
    final opening = c.connect(device(1));
    await tester.pump();
    expect(c.streaming, isTrue);
    camera.listGate = Completer();
    camera.stopGate = Completer();
    final listing = c.refreshDevices();
    final closing = c.disconnect();
    c.dispose();
    camera.listGate!.complete();
    camera.stopGate!.complete();
    await tester.pump(ms(120));
    await Future.wait([opening, listing, closing]);
    expect(c.devices, isEmpty);
    expect(camera.commands, isEmpty);
    expect(tester.takeException(), isNull);
  });

  Future<void> startV1(WidgetTester tester, ProbeController c) async {
    camera.publishT2(1, 5530, fpa: 9700);
    final opening = c.connect(device(1, v1: true));
    await tester.pump();
    await tester.pump(ms(200));
    await opening;
    await tester.pump(ms(1240));
    expect(c.streamStalled, isFalse);
    camera.publishT2(2, 5530, fpa: 9700);
    await tester.pump(ms(40));
  }

  for (final stop in [true, false]) {
    testWidgets(
      'late ${stop ? "stop" : "close"} drains behind a fresh session',
      (tester) async {
        final replacement = _Camera();
        addTearDown(replacement.errors.close);
        final c = controller(tester, replacement: replacement);
        addTearDown(c.dispose);
        await startV1(tester, c);
        final gate = Completer<void>();
        if (stop) {
          camera.stopGate = gate;
        } else {
          camera.closeGate = gate;
        }
        final closing = c.disconnect();
        await tester.pump();
        await tester.pump(ms(2210));
        await closing;
        expect(c.status, contains('timed out'));
        expect(camera.disposed, isFalse);
        final opening = c.connect(device(2, v1: true));
        replacement.publish(1);
        await tester.pump();
        await tester.pump(ms(200));
        await opening;
        expect(replacement.openedDeviceId, 2);
        expect(c.streaming, isTrue);
        gate.complete();
        await tester.pump();
        expect(camera.disposed, isTrue);
        expect(replacement.isPreviewing, isTrue);
        expect(c.device?.deviceId, 2);
      },
    );
  }

  testWidgets(
    'inactive keeps polling, hidden freezes, resumed skips the sleep gap',
    (tester) async {
      final c = controller(tester);
      addTearDown(c.dispose);
      await startV1(tester, c);
      c.updateLifecycle(ui.AppLifecycleState.inactive, active: false);
      final before = camera.polls;
      await tester.pump(ms(80));
      expect(camera.polls, before + 2);
      c.updateLifecycle(ui.AppLifecycleState.hidden, active: false);
      final tick = c.frameTick.value;
      final gaps = c.sequenceGaps;
      camera.publishT2(1000, 5530, fpa: 9700);
      await tester.pump(ms(2999));
      expect(c.frameTick.value, tick);
      expect(camera.polls, before + 2);
      expect(c.streaming, isTrue);
      c.updateLifecycle(ui.AppLifecycleState.resumed, active: false);
      await tester.pump();
      expect(c.frameTick.value, greaterThan(tick));
      expect(c.sequenceGaps, gaps);
      expect(camera.usb, ['open 1', 'start']);
      expect(c.streamStalled, isFalse);
      await tester.pump(ms(1960));
      expect(c.streamStalled, isFalse);
      await tester.pump(ms(40));
      expect(c.streamStalled, isTrue);
    },
  );

  testWidgets(
    'last background task pauses polling until another task or resume',
    (tester) async {
      final c = controller(tester);
      addTearDown(c.dispose);
      await startV1(tester, c);
      c.updateLifecycle(ui.AppLifecycleState.paused, active: true);
      final before = camera.polls;
      await tester.pump(ms(80));
      expect(camera.polls, before + 2);
      c.updateLifecycle(null, active: false);
      c.updateLifecycle(ui.AppLifecycleState.inactive, active: false);
      await tester.pump(ms(2900));
      expect(camera.polls, before + 2);
      c.updateLifecycle(null, active: true);
      expect(camera.polls, before + 3);
      expect(c.streamStalled, isFalse);
      c.updateLifecycle(null, active: false);
      await c.disconnect();
      c.updateLifecycle(ui.AppLifecycleState.resumed, active: false);
      expect(c.streaming, isFalse);
      expect(camera.polls, before + 3);
    },
  );

  void lifecycle(
    ProbeController c,
    ui.AppLifecycleState state, {
    bool active = false,
  }) {
    // Same order as ViewerPage, including its delayed foreground scan.
    c.setUsbForeground(state == ui.AppLifecycleState.resumed);
    c.updateLifecycle(state, active: active);
  }

  testWidgets(
    'idle grace starts on hidden once, cold session resumes cleanly',
    (tester) async {
      final c = controller(tester);
      addTearDown(c.dispose);
      camera.publishT2(1, 9000);
      final opened = c.connect(device(1, v1: true));
      await tester.pump();
      await tester.pump(ms(240));
      await opened;
      c.fixedScale = true;
      c.log('before suspend');
      expect(c.coldPreview, isTrue);
      lifecycle(c, ui.AppLifecycleState.inactive);
      await tester.pump(ms(3100));
      expect(c.pollingPaused, isFalse);
      lifecycle(c, ui.AppLifecycleState.hidden);
      await tester.pump(ms(2000));
      lifecycle(c, ui.AppLifecycleState.paused);
      await tester.pump(ms(999));
      expect(camera.usb, ['open 1', 'start']);
      await tester.pump(ms(1));
      expect(camera.usb, ['open 1', 'start', 'stop', 'close']);
      expect(camera.openedDeviceId, isNull);
      expect(c.streaming, isFalse);
      expect(c.status, 'Paused in background');
      expect(c.coldPreview, isTrue);
      await tester.pump(ms(33000));
      lifecycle(c, ui.AppLifecycleState.resumed);
      await tester.pump();
      await tester.pump(ms(600));
      expect(camera.scans, 1);
      expect(camera.usb, [
        'open 1',
        'start',
        'stop',
        'close',
        'open 1',
        'start',
      ]);
      expect(c.streaming, isTrue);
      expect(c.coldPreview, isTrue);
      expect(c.fixedScale, isTrue);
      expect(c.logLines.join(), contains('before suspend'));
      expect(camera.resets, 0);
    },
  );

  testWidgets(
    'active background tasks cancel release until the last finishes',
    (tester) async {
      final c = controller(tester);
      addTearDown(c.dispose);
      await startV1(tester, c);
      lifecycle(c, ui.AppLifecycleState.paused, active: true);
      await tester.pump(ms(3500));
      expect(c.pollingPaused, isFalse);
      c.updateLifecycle(null, active: false);
      await tester.pump(ms(2900));
      c.updateLifecycle(null, active: true);
      await tester.pump(ms(3100));
      expect(camera.isPreviewing, isTrue);
      c.updateLifecycle(null, active: false);
      await tester.pump(ms(2999));
      expect(camera.usb, ['open 1', 'start']);
      await tester.pump(ms(1));
      expect(camera.usb, ['open 1', 'start', 'stop', 'close']);
    },
  );

  for (final suspended in [false, true]) {
    testWidgets('manual disconnect wins over resume (released=$suspended)', (
      tester,
    ) async {
      final c = controller(tester);
      addTearDown(c.dispose);
      await startV1(tester, c);
      if (!suspended) await c.disconnect();
      lifecycle(c, ui.AppLifecycleState.paused);
      await tester.pump(ms(3100));
      if (suspended) await c.disconnect();
      lifecycle(c, ui.AppLifecycleState.resumed);
      await tester.pump(ms(2500));
      expect(camera.opens, 1);
      expect(camera.scans, 0);
      expect(c.streaming, isFalse);
    });
  }

  for (final manual in [false, true]) {
    testWidgets('resume waits for both stop and close (manual=$manual)', (
      tester,
    ) async {
      final c = controller(tester);
      addTearDown(c.dispose);
      await startV1(tester, c);
      camera.stopGate = Completer();
      camera.closeGate = Completer();
      lifecycle(c, ui.AppLifecycleState.paused);
      await tester.pump(ms(3000));
      lifecycle(c, ui.AppLifecycleState.resumed);
      if (manual) unawaited(c.connect(device(2, v1: true)));
      await tester.pump(ms(500));
      expect(camera.opens, 1);
      camera.stopGate!.complete();
      await tester.pump(ms(500));
      expect(camera.usb, ['open 1', 'start', 'stop']);
      expect(camera.scans, 0);
      camera.closeGate!.complete();
      await tester.pump();
      await tester.pump(ms(600));
      expect(camera.usb, [
        'open 1',
        'start',
        'stop',
        'close',
        manual ? 'open 2' : 'open 1',
        'start',
      ]);
      expect(camera.scans, manual ? 0 : 1);
      expect(c.streaming, isTrue);
    });
  }

  testWidgets('background cancels late open before resuming the same camera', (
    tester,
  ) async {
    final c = controller(tester);
    addTearDown(c.dispose);
    camera.openGate = Completer();
    final first = c.connect(device(1));
    await tester.pump();
    lifecycle(c, ui.AppLifecycleState.paused);
    await tester.pump(ms(3000));
    expect(camera.usb, ['open 1', 'close']);
    lifecycle(c, ui.AppLifecycleState.resumed);
    await tester.pump(ms(500));
    expect(camera.opens, 1);
    camera.openGate!.complete();
    await tester.pump();
    await first;
    await tester.pump(ms(500));
    expect(camera.usb, ['open 1', 'close', 'close', 'open 1', 'start']);
    expect(c.streaming, isTrue);
  });

  testWidgets(
    'resume closes failed preview, resets once and follows a new USB id',
    (tester) async {
      final c = controller(tester);
      addTearDown(c.dispose);
      await startV1(tester, c);
      lifecycle(c, ui.AppLifecycleState.paused);
      await tester.pump(ms(3000));
      camera.usb.clear();
      camera.failedStarts = 1;
      camera.onReset = () {
        camera.events.add(
          UvcDeviceEvent(type: UvcDeviceEventType.detached, device: device(1)),
        );
        camera.bus = [device(7, v1: true)];
        camera.events.add(
          UvcDeviceEvent(
            type: UvcDeviceEventType.attached,
            device: camera.bus.single,
          ),
        );
      };
      lifecycle(c, ui.AppLifecycleState.resumed);
      await tester.pump();
      await tester.pump(ms(399));
      expect(camera.usb, ['open 1', 'start', 'close', 'reset 1']);
      await tester.pump(ms(1));
      await tester.pump(ms(600));
      expect(camera.usb, [
        'open 1',
        'start',
        'close',
        'reset 1',
        'open 7',
        'start',
      ]);
      expect(c.device?.deviceId, 7);
      expect(c.streaming, isTrue);
    },
  );

  testWidgets('stalled manual reconnect recovers a native open failure once', (
    tester,
  ) async {
    final c = controller(tester);
    addTearDown(c.dispose);
    await startV1(tester, c);
    await tester.pump(ms(2100));
    expect(c.streamStalled, isTrue);
    camera.openError = const UvcException(code: UvcErrorCode.io);
    camera.onReset = () => camera.openError = null;
    final reconnecting = c.reconnect();
    await tester.pump();
    await tester.pump(ms(650));
    await reconnecting;
    expect(camera.resets, 1);
    expect(camera.opens, 3);
    expect(c.streaming, isTrue);
    expect(c.streamStalled, isFalse);
  });

  testWidgets(
    'failed reset and second start failure never schedule further retries',
    (tester) async {
      final c = controller(tester);
      addTearDown(c.dispose);
      camera.failedStarts = 2;
      camera.resetResult = false;
      final connecting = c.autoConnect();
      await tester.pump();
      await tester.pump(ms(5000));
      await connecting;
      expect(camera.resets, 1);
      expect(camera.opens, 2);
      expect(camera.openedDeviceId, isNull);
      expect(c.status, 'Stream did not start');
      expect(c.logLines.last, contains('USB retry failed'));
    },
  );

  testWidgets(
    'manual disconnect cancels recovery and new open waits for reset',
    (tester) async {
      final c = controller(tester);
      addTearDown(c.dispose);
      camera.resetGate = Completer();
      camera.failOpen = true;
      final first = c.connect(device(1));
      await tester.pump();
      expect(camera.resets, 1);
      await c.disconnect();
      camera.failOpen = false;
      final next = c.connect(device(2, v1: true));
      await tester.pump(ms(500));
      expect(camera.opens, 1);
      camera.resetGate!.complete();
      await tester.pump();
      await first;
      await tester.pump(ms(600));
      await next;
      expect(camera.usb, ['open 1', 'close', 'reset 1', 'open 2', 'start']);
    },
  );

  for (final reason in ['camera', 'USB', 'access', 'removed', 'unauthorized']) {
    testWidgets('no reset or retry on $reason', (tester) async {
      final c = controller(tester);
      addTearDown(c.dispose);
      camera.cameraGranted = reason != 'camera';
      if (reason == 'USB') {
        camera.openError = PlatformException(code: 'permission_denied');
      }
      if (reason == 'access') {
        camera.openError = const UvcException(code: UvcErrorCode.access);
      }
      if (reason == 'removed') camera.bus = [];
      if (reason == 'unauthorized') camera.bus = [device(1, authorized: false)];
      camera.failOpen = true;
      await c.connect(device(1));
      await tester.pump(ms(5000));
      expect(camera.resets, 0);
      expect(camera.opens, reason == 'camera' ? 0 : 1);
      expect(c.streaming, isFalse);
    });
  }

  testWidgets('late USB attach after reset cannot create a reset loop', (
    tester,
  ) async {
    final c = controller(tester);
    addTearDown(c.dispose);
    camera.failOpen = true;
    camera.onReset = () => camera.bus = [];
    final opening = c.autoConnect();
    await tester.pump();
    await tester.pump(ms(500));
    await opening;
    expect(camera.opens, 1);
    camera.bus = [device(8)];
    camera.events.add(
      UvcDeviceEvent(
        type: UvcDeviceEventType.attached,
        device: camera.bus.single,
      ),
    );
    await tester.pump(ms(2000));
    expect(camera.opens, 2);
    expect(camera.resets, 1);
    expect(c.streaming, isFalse);
  });

  testWidgets(
    'background stop timeout isolates orphan and resumes only on replacement',
    (tester) async {
      final replacement = _Camera();
      addTearDown(replacement.events.close);
      addTearDown(replacement.errors.close);
      final c = controller(tester, replacement: replacement);
      addTearDown(c.dispose);
      await startV1(tester, c);
      camera.stopGate = Completer();
      lifecycle(c, ui.AppLifecycleState.paused);
      await tester.pump(ms(5300));
      expect(c.status, 'Paused in background');
      expect(camera.disposed, isFalse);
      replacement.publishT2(1, 5530, fpa: 9700);
      lifecycle(c, ui.AppLifecycleState.resumed);
      await tester.pump();
      await tester.pump(ms(600));
      expect(replacement.isPreviewing, isTrue);
      camera.stopGate!.complete();
      await tester.pump();
      expect(camera.disposed, isTrue);
      expect(replacement.usb, ['open 1', 'start']);
      expect(c.streaming, isTrue);
    },
  );

  test('legacy camera has no reset support', () async {
    final UvcCamera camera = _LegacyCamera();
    expect(await camera.resetUsbDevice(1), isFalse);
  });

  testWidgets('RAW actions reject an absent camera', (tester) async {
    final c = controller(tester);
    addTearDown(c.dispose);
    expect(c.startRaw(sequence: false), isFalse);
    expect(c.startRaw(sequence: true), isFalse);
    expect(c.rawCapture.busy, isFalse);
  });

  testWidgets('resume detects an unplug missed in background and rescans', (
    tester,
  ) async {
    final c = controller(tester);
    addTearDown(c.dispose);
    await startV1(tester, c);
    c.updateLifecycle(ui.AppLifecycleState.paused, active: false);
    camera.emptyScans = 1;
    c.updateLifecycle(ui.AppLifecycleState.resumed, active: false);
    await tester.pump();
    await tester.pump(ms(200));
    expect(camera.opens, 2);
    expect(c.streaming, isTrue);
  });

  test(
    'disconnect seals a live RAW sequence with camera and filter metadata',
    () async {
      final dir = await Directory.systemTemp.createTemp('raw-stream');
      final raw = RawCapture(directory: () async => dir);
      final c = ProbeController(
        camera: camera,
        rawCapture: raw,
        rawModeDelay: Duration.zero,
        settleDelay: ms(80),
        decodePixels: (_, _, _) async => newImage(),
      );
      try {
        camera.publishT2(1, 5530);
        await c.connect(device(1, v1: true));
        expect(c.startRaw(sequence: true), isTrue);
        final received = c.framesReceived;
        camera.publishT2(2, 5600);
        while (c.framesReceived == received && raw.recording) {
          await Future<void>.delayed(ms(10));
        }
        await c.disconnect();
        expect(raw.recording, isFalse);
        await raw.stop();
        final path = raw.last!.path;
        final frames = await RawCapture.read(File(path));
        expect(frames.single.bytes, camera.raw!.bytes);
        final index = jsonDecode(
          await File(path.replaceFirst('.rawseq', '.json')).readAsString(),
        );
        final meta = index['frames'].single;
        expect(meta['revision'], 'v1');
        expect(meta['maxSlope'], 2.2);
        expect(meta['telemetry']['shutterRaw'], 2866);
        expect(meta['imageHeight'], 192);
      } finally {
        c.dispose();
        await raw.stop();
        await dir.delete(recursive: true);
      }
    },
  );

  testWidgets('duplicate sequence stalls at two seconds and resumes', (
    tester,
  ) async {
    final c = controller(tester);
    addTearDown(c.dispose);
    await startV1(tester, c);
    expect(c.lastPublishedAt, isNotNull);
    c.fps = 25;
    await tester.pump(ms(1960));
    expect(c.streamStalled, isFalse);
    await tester.pump(ms(40));
    expect(c.streamStalled, isTrue);
    expect(c.fps, 0);
    expect(c.status, 'Camera stream stalled');
    camera.publish(3);
    await tester.pump(ms(40));
    expect(c.streamStalled, isFalse);
    expect(c.status, 'Streaming');
  });

  testWidgets('new invalid sequences cannot hide a frozen image', (
    tester,
  ) async {
    final c = controller(tester);
    addTearDown(c.dispose);
    await startV1(tester, c);
    final stamp = c.lastPublishedAt;
    for (int i = 3; i <= 54; i++) {
      camera.publish(i, bad: true);
      await tester.pump(ms(40));
    }
    expect(c.streamStalled, isTrue);
    await c.setPlateauHe(true);
    await tester.pump();
    expect(c.lastPublishedAt, stamp);
    expect(c.streamStalled, isTrue);
  });

  testWidgets('failed and hung decodes recover and retire late images', (
    tester,
  ) async {
    final late = Completer<ui.Image>();
    var calls = 0;
    final c = controller(
      tester,
      decode: () async {
        calls++;
        if (calls == 2) throw StateError('decode');
        if (calls == 3) return late.future;
        return newImage();
      },
    );
    addTearDown(c.dispose);
    await startV1(tester, c);
    for (int i = 3; i <= 53; i++) {
      camera.publish(i);
      await tester.pump(ms(40));
    }
    expect(c.streamStalled, isTrue);
    expect(calls, 3);
    camera.publish(54);
    await tester.pump(ms(40));
    expect(c.streamStalled, isFalse);
    final current = c.image;
    final stale = newImage();
    late.complete(stale);
    await tester.pump();
    expect(stale.debugDisposed, isTrue);
    expect(c.image, same(current));
  });

  testWidgets('recovered low frames cannot mask a broken renderer', (
    tester,
  ) async {
    var fail = false;
    final c = controller(
      tester,
      decode: () async {
        if (fail) throw StateError('decode');
        return newImage();
      },
    );
    addTearDown(c.dispose);
    await startV1(tester, c);
    fail = true;
    for (int seq = 3; seq <= 58; seq++) {
      camera.publishT2(seq, seq.isOdd ? 9500 : 1700);
      await tester.pump(ms(40));
      if (seq == 51) expect(c.streamStalled, isFalse);
      if (seq == 52) expect(c.streamStalled, isTrue);
    }
    expect(c.coldPreview, isTrue);
    expect(c.streamStalled, isTrue);
  });

  testWidgets(
    'pending RAW allows polling and cannot trigger shutter after disconnect',
    (tester) async {
      final c = controller(tester);
      addTearDown(c.dispose);
      camera.controlGate = Completer<void>();
      final opening = c.connect(device(1, v1: true));
      await tester.pump();
      await tester.pump(ms(120));
      camera.publish(1);
      await tester.pump(ms(40));
      expect(c.framesReceived, 1);
      await c.disconnect();
      camera.controlGate!.complete();
      await opening;
      expect(camera.commands, [T2sCommand.rawMode]);
      expect(c.streaming, isFalse);
    },
  );

  testWidgets(
    'short sequence gap matches contiguous RAW exposure and curve at equal dt',
    (tester) async {
      Future<(double, double, List<double>)> replay(int step, int delay) async {
        final c = controller(tester);
        await c.setPlateauHe(true);
        await startV1(tester, c);
        await tester.pump(ms(delay - 40));
        camera.publishT2(2 + step, 5750, fpa: 9700);
        final words = ByteData.sublistView(camera.raw!.bytes);
        for (int i = 0; i < 256 * 192; i++) {
          words.setUint16(2 * i, 5250 + i % 950, Endian.little);
        }
        await tester.pump(ms(40));
        expect(c.sequenceGaps, step - 1);
        final result = (c.scaleLow, c.scaleHigh, c.displayCurve!);
        await c.disconnect();
        c.dispose();
        return result;
      }

      final normal = await replay(1, 80);
      final gap = await replay(2, 80);
      expect(gap.$1, normal.$1);
      expect(gap.$2, normal.$2);
      expect(gap.$3, normal.$3);
      final reset = await replay(2, 600);
      expect(reset.$1, isNot(gap.$1));
      expect(reset.$3, isNot(gap.$3));
    },
  );

  for (final fatal in ['USB transfer stall', 'ENODEV', null]) {
    testWidgets('stream loss on ${fatal ?? "ten consecutive errors"}', (
      tester,
    ) async {
      final c = controller(tester);
      final opening = c.connect(device(1));
      await tester.pump();
      camera.error('Frame too small: EIO');
      camera.error('Frame too small: EIO');
      expect(c.streaming, isTrue);
      if (fatal == null) {
        for (int i = 0; i < 9; i++) {
          camera.error('bad packet');
        }
        expect(c.streaming, isTrue);
        camera.publish(1);
        await tester.pump(ms(40));
        for (int i = 0; i < 9; i++) {
          camera.error('bad packet');
        }
        expect(c.streaming, isTrue);
      }
      camera.error(fatal ?? 'bad packet');
      expect(c.streaming, isFalse);
      await tester.pump(ms(300));
      await opening;
      expect(c.status, 'Camera stream lost');
      c.dispose();
    });
  }

  for (final message in [
    'Raw mode command failed',
    'Camera frames could not be decoded',
    'No frames received from camera',
  ]) {
    testWidgets('calibration timeout and retry: $message', (tester) async {
      final c = controller(tester);
      camera.failRaw = message.startsWith('Raw');
      if (message.startsWith('Camera')) camera.publish(1, bad: true);
      final opening = c.connect(device(1));
      await tester.pump();
      await tester.pump(ms(310));
      await opening;
      expect(c.calibrationPending, isFalse);
      expect(c.calibrationError, message);
      expect(c.status, message);
      camera.failRaw = false;
      final retry = c.retryCalibration();
      await tester.pump();
      expect(camera.opens, 2);
      expect(c.calibrationError, isNull);
      expect(c.calibrationPending, isTrue);
      await c.disconnect();
      await tester.pump(ms(110));
      await retry;
      c.dispose();
    });
  }

  testWidgets('immediate retry never reactivates the previous shutter loop', (
    tester,
  ) async {
    final c = ProbeController(
      camera: camera,
      now: tester.binding.clock.now,
      rawModeDelay: ms(100),
      settleDelay: ms(100),
      shutterSettleTimeout: Duration.zero,
      shutterKeepAliveDelay: ms(400),
    );
    final opening = c.connect(device(1));
    await tester.pump();
    c.frame = T2sFrame.decode(buildFrame(), 256, 196);
    await tester.pump(ms(200));
    for (int i = 0; i < 15; i++) {
      c.frame = T2sFrame.decode(buildFrame(), 256, 196);
      await tester.pump(ms(30));
    }
    await opening;
    expect(c.correction, isNotNull);
    expect(c.calibrationError, isNull);
    camera.commands.clear();
    final retry = c.retryCalibration();
    await tester.pump(ms(360));
    expect(camera.commands, [T2sCommand.shutter]);
    await c.disconnect();
    await tester.pump(ms(450));
    await retry;
    c.dispose();
  });

  testWidgets('insufficient shutter references allow another attempt', (
    tester,
  ) async {
    final c = controller(tester, failShutter: true);
    final opening = c.connect(device(1));
    await tester.pump();
    c.frame = T2sFrame.decode(buildFrame(), 256, 196);
    await tester.pump(ms(250));
    await opening;
    expect(c.calibrationError, 'Shutter calibration failed');
    expect(c.calibrationPending, isFalse);
    await c.retryCalibration();
    expect(camera.commands.where((v) => v == T2sCommand.shutter).length, 2);
    expect(camera.opens, 1);
    await tester.pump(ms(50));
    c.dispose();
  });

  test(
    'pending decode redraws with latest settings and cannot refill after disconnect',
    () async {
      var now = DateTime.now();
      final c = ProbeController(
        camera: camera,
        now: () => now,
        monotonic: () => Duration(milliseconds: now.millisecondsSinceEpoch),
        rawModeDelay: Duration.zero,
        settleDelay: ms(60),
      );
      addTearDown(c.dispose);
      camera.publish(1);
      await c.connect(device(1, v1: true));
      Future<void> rendered() async {
        final done = Completer<void>();
        void tick() => done.complete();
        c.frameTick.addListener(tick);
        try {
          await done.future.timeout(const Duration(seconds: 3));
        } finally {
          c.frameTick.removeListener(tick);
        }
      }

      now = now.add(ms(1250));
      camera.publish(2);
      if (c.image == null) await rendered();
      final before = c.frameTick.value;
      final ready = rendered();
      unawaited(c.setDdeStrength(0.3, persist: false));
      unawaited(c.setEnhanceMode(EnhanceMode.off));
      unawaited(c.setPlateauHe(false));
      c.setDisplaySource(DisplaySource.rawCounts);
      await ready;
      expect(c.frameTick.value, before + 1);
      final pixels = await c.image!.toByteData();
      final reference = rendered();
      c.setDisplaySource(DisplaySource.rawCounts);
      await reference;
      expect(
        (await c.image!.toByteData())!.buffer.asUint8List(),
        pixels!.buffer.asUint8List(),
      );
      final last = c.frameTick.value;
      c.setDisplaySource(DisplaySource.temperature);
      await c.disconnect();
      await Future<void>.delayed(ms(100));
      expect(c.image, isNull);
      expect(c.frameTick.value, last);
    },
  );
}
