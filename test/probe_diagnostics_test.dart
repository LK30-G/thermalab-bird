import 'package:flutter_test/flutter_test.dart';
import 'package:t2s_thermal/probe/probe_diagnostics.dart';
import 'package:t2s_thermal/render/thermal_enhance.dart';
import 'package:t2s_thermal/t2s/temperature_model.dart';

void main() {
  test('transport loss is fatal except for transient warmup frames', () {
    final classifier = StreamErrorClassifier()
      ..resetForConnect(requiresRawMode: true);
    for (final message in [
      'DISCONNECT',
      'No device',
      'device not found',
      'pipe',
      'IO error',
      'USB transfer stall',
      'Fatal',
      'stream stopped',
      'ENODEV',
      'EIO',
      'EPIPE',
    ]) {
      expect(StreamErrorClassifier.isFatalStreamError(message), isTrue);
      expect(classifier.classify(message).isFatal, isTrue);
    }
    expect(classifier.classify('bad packet').isFatal, isFalse);
    final warmup = classifier.classify('Frame too small: EIO');
    expect(warmup.isWarmupTransient, isTrue);
    expect(warmup.isFatal, isFalse);
  });

  group('ProbeLogBuffer duplicate folding', () {
    test('folds adjacent identical lines with updated timestamp and repeat count', () {
      final ProbeLogBuffer buf = ProbeLogBuffer(maxLines: 10);
      final DateTime t0 = DateTime(2026, 12, 9, 21, 42, 57);

      buf.add('No UVC device found', now: t0);
      buf.add('No UVC device found', now: t0.add(const Duration(seconds: 2)));
      buf.add('No UVC device found', now: t0.add(const Duration(seconds: 10)));

      expect(buf.lines, <String>['21:43:07 No UVC device found (x3)']);

      // Distinct message resets the fold run.
      buf.add('USB attached: DV-DP09', now: t0.add(const Duration(seconds: 12)));
      buf.add('No UVC device found', now: t0.add(const Duration(seconds: 20)));
      expect(buf.lines, <String>[
        '21:43:07 No UVC device found (x3)',
        '21:43:09 USB attached: DV-DP09',
        '21:43:17 No UVC device found',
      ]);
    });

    test('enforces maxLines ring buffer capacity and clear resets state', () {
      final ProbeLogBuffer buf = ProbeLogBuffer(maxLines: 3);
      final DateTime t0 = DateTime(2026, 12, 9, 10, 0, 0);
      buf.add('a', now: t0);
      buf.add('b', now: t0);
      buf.add('c', now: t0);
      buf.add('d', now: t0);
      expect(buf.lines, <String>['10:00:00 b', '10:00:00 c', '10:00:00 d']);

      buf.clear();
      expect(buf.lines, isEmpty);
      buf.add('d', now: t0);
      expect(buf.lines, <String>['10:00:00 d']);
    });
  });

  group('StreamErrorClassifier startup short-frame demotion', () {
    const String shortFrame =
        'Frame too small for format=YUYV width=256 height=196 expected>=100352 actual=96768';

    test('demotes transient short frame before raw mode / within 1.5s warmup window', () {
      final StreamErrorClassifier c = StreamErrorClassifier(
        warmupWindow: const Duration(milliseconds: 1500),
        maxWarmupTransientShortFrames: 2,
      );
      final DateTime start = DateTime(2026, 12, 9, 13, 44, 10);
      c.resetForConnect(requiresRawMode: true, now: start);

      // Single transient short frame right after preview start, before 0x8004 raw mode.
      final StreamErrorClassification first = c.classify(
        shortFrame,
        now: start.add(const Duration(milliseconds: 200)),
      );
      expect(first.isWarmupTransient, isTrue);
      expect(first.logMessage, startsWith('Warmup dropped short frame:'));

      // Second transient short frame right after raw mode within 1.5s window.
      c.markRawModeSent();
      final StreamErrorClassification second = c.classify(
        shortFrame,
        now: start.add(const Duration(milliseconds: 800)),
      );
      expect(second.isWarmupTransient, isTrue);

      // Persistent 3rd short frame still inside warmup is escalated as a real error.
      final StreamErrorClassification third = c.classify(
        shortFrame,
        now: start.add(const Duration(milliseconds: 900)),
      );
      expect(third.isWarmupTransient, isFalse);
      expect(third.logMessage, startsWith('Stream error:'));
    });

    test('reports short frames after warmup and non-short-frame errors as real errors', () {
      final StreamErrorClassifier c = StreamErrorClassifier(
        warmupWindow: const Duration(milliseconds: 1500),
      );
      final DateTime start = DateTime(2026, 12, 9, 18, 6, 36);
      c.resetForConnect(requiresRawMode: true, now: start);

      // Non-short-frame errors are NEVER demoted, even during warmup.
      final StreamErrorClassification other = c.classify(
        'USB transfer stall',
        now: start.add(const Duration(milliseconds: 100)),
      );
      expect(other.isWarmupTransient, isFalse);
      expect(other.logMessage, 'Stream error: USB transfer stall');

      // After raw mode is sent and warmup window elapses, short frames are real errors.
      c.markRawModeSent();
      final StreamErrorClassification lateShort = c.classify(
        shortFrame,
        now: start.add(const Duration(milliseconds: 2000)),
      );
      expect(lateShort.isWarmupTransient, isFalse);
      expect(lateShort.logMessage, startsWith('Stream error:'));
    });
  });

  group('Diagnostics serial fallback & report settings fields', () {
    test('falls back to frame metadata serial when USB serial is empty', () {
      final ResolvedSerial fromMeta = resolveDeviceSerial(
        usbSerial: '',
        metadataSerial: 'LG1755',
      );
      expect(fromMeta.serial, 'LG1755');
      expect(fromMeta.source, 'metadata');
      expect(fromMeta.fromMetadata, isTrue);

      final ResolvedSerial fromUsb = resolveDeviceSerial(
        usbSerial: 'USB999',
        metadataSerial: 'LG1755',
      );
      expect(fromUsb.serial, 'USB999');
      expect(fromUsb.source, 'usb');
      expect(fromUsb.fromMetadata, isFalse);

      final ResolvedSerial none = resolveDeviceSerial(
        usbSerial: '  ',
        metadataSerial: '',
      );
      expect(none.isEmpty, isTrue);
      expect(none.source, 'none');

      final Map<String, Object?> deviceMap = buildDiagnosticsDeviceMap(
        usbId: '1514:0001',
        manufacturer: 'Infiray',
        product: 'DV-DP09',
        usbSerial: '',
        metadataSerial: 'LG1755',
      );
      expect(deviceMap['usbId'], '1514:0001');
      expect(deviceMap['product'], 'DV-DP09');
      expect(deviceMap['serial'], 'LG1755');
      expect(deviceMap['serialSource'], 'metadata');
    });

    test('includes all P2 rendering enhancement fields in diagnostics settings map', () {
      final Map<String, Object?> settingsMap = buildDiagnosticsSettingsMap(
        modelSettings: const ModelSettings(
          revision: HardwareRevision.v1,
          shutterSource: ShutterSource.register,
        ),
        shutterCorrection: false,
        deadPixels: null,
        enhanceMode: EnhanceMode.bird,
        enhanceStrength: 0.5,
        ddeStrength: 0.6,
        plateauHe: true,
        shaderLoaded: true,
      );

      expect(settingsMap['revision'], 'v1');
      expect(settingsMap['shutterSource'], 'register');
      expect(settingsMap['enhanceEnabled'], isTrue);
      expect(settingsMap['enhanceMode'], 'bird');
      expect(settingsMap['enhanceStrength'], 0.5);
      expect(settingsMap['ddeStrength'], 0.6);
      expect(settingsMap['plateauHe'], isTrue);
      expect(settingsMap['shaderLoaded'], isTrue);

      final Map<String, Object?> offMap = buildDiagnosticsSettingsMap(
        modelSettings: const ModelSettings(revision: HardwareRevision.v1),
        shutterCorrection: false,
        deadPixels: 0,
        enhanceMode: EnhanceMode.off,
        enhanceStrength: 0.0,
        ddeStrength: 0.0,
        plateauHe: false,
        shaderLoaded: false,
      );
      expect(offMap['enhanceEnabled'], isFalse);
      expect(offMap['enhanceMode'], 'off');
      expect(offMap['shaderLoaded'], isFalse);
    });
  });
}
