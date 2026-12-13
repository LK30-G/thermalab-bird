// Pure-Dart diagnostics helpers for ProbeController:
//   - Adjacent-duplicate log folding (stops repeated "No UVC device found" spam)
//   - Startup/mode-switch transient short-frame classification
//   - Device serial fallback (USB serial -> frame metadata serial)
//   - Diagnostics JSON builders (device & settings including P2 enhance fields)

import '../render/thermal_enhance.dart';
import '../t2s/temperature_model.dart';

/// Ring-buffered log with adjacent-duplicate folding.
///
/// Consecutive identical messages update the last entry's timestamp and append
/// a repeat count `(xN)` rather than flooding the log during reconnect polling.
class ProbeLogBuffer {
  ProbeLogBuffer({this.maxLines = 300});

  final int maxLines;
  final List<String> lines = <String>[];

  String? _lastMessage;
  int _lastCount = 0;

  /// Records [message] at [now] (defaults to `DateTime.now()`).
  /// Returns the resulting formatted line.
  String add(String message, {DateTime? now}) {
    final DateTime t = now ?? DateTime.now();
    final String ts =
        '${t.hour.toString().padLeft(2, '0')}:'
        '${t.minute.toString().padLeft(2, '0')}:'
        '${t.second.toString().padLeft(2, '0')}';

    if (lines.isNotEmpty && _lastMessage == message) {
      _lastCount++;
      final String folded = '$ts $message (x$_lastCount)';
      lines[lines.length - 1] = folded;
      return folded;
    }

    _lastMessage = message;
    _lastCount = 1;
    final String line = '$ts $message';
    lines.add(line);
    if (lines.length > maxLines) {
      lines.removeAt(0);
    }
    return line;
  }

  void clear() {
    lines.clear();
    _lastMessage = null;
    _lastCount = 0;
  }
}

/// Classification result for a UVC stream error event.
class StreamErrorClassification {
  const StreamErrorClassification({
    required this.isWarmupTransient,
    this.isFatal = false,
    required this.logMessage,
  });

  /// True when a transient short frame during startup/mode switch was demoted
  /// to an informational warmup drop instead of an error.
  final bool isWarmupTransient;
  final bool isFatal;

  /// Formatted message ready for [ProbeLogBuffer.add].
  final String logMessage;
}

/// Classifies UVC stream errors, demoting occasional transient short frames
/// during the initial startup / raw-mode switch window while reporting
/// persistent or post-warmup short frames as real stream errors.
class StreamErrorClassifier {
  StreamErrorClassifier({
    this.warmupWindow = const Duration(milliseconds: 1500),
    this.maxWarmupTransientShortFrames = 2,
  });

  final Duration warmupWindow;
  final int maxWarmupTransientShortFrames;

  bool _requiresRawMode = false;
  bool _rawModeSent = false;
  int _warmupShortFrames = 0;
  DateTime? _streamStart;

  /// Resets state when starting a new camera connection / preview.
  void resetForConnect({
    required bool requiresRawMode,
    DateTime? now,
  }) {
    _requiresRawMode = requiresRawMode;
    _rawModeSent = !requiresRawMode;
    _warmupShortFrames = 0;
    _streamStart = now ?? DateTime.now();
  }

  /// Marks that the raw-mode command (`0x8004`) has been sent.
  void markRawModeSent() {
    _rawModeSent = true;
  }

  /// Resets state on disconnect.
  void reset() {
    _requiresRawMode = false;
    _rawModeSent = false;
    _warmupShortFrames = 0;
    _streamStart = null;
  }

  static bool isFatalStreamError(String message) {
    final String lower = message.toLowerCase();
    return const [
      'disconnect',
      'no device',
      'device not found',
      'pipe',
      'io error',
      'usb transfer',
      'fatal',
      'stream stopped',
      'enodev',
      'eio',
      'epipe',
    ].any(lower.contains);
  }

  static bool isShortFrameError(String message) =>
      message.startsWith('Frame too small');

  /// Classifies [message] arriving at [now] (or with explicit [elapsed]).
  StreamErrorClassification classify(
    String message, {
    DateTime? now,
    Duration? elapsed,
  }) {
    if (isShortFrameError(message)) {
      final Duration dt = elapsed ??
          (_streamStart == null
              ? warmupWindow + const Duration(seconds: 1)
              : (now ?? DateTime.now()).difference(_streamStart!));
      final bool beforeRawMode = _requiresRawMode && !_rawModeSent;
      final bool inWarmupWindow = beforeRawMode || dt < warmupWindow;

      if (inWarmupWindow &&
          _warmupShortFrames < maxWarmupTransientShortFrames) {
        _warmupShortFrames++;
        return StreamErrorClassification(
          isWarmupTransient: true,
          logMessage: 'Warmup dropped short frame: $message',
        );
      }
    }
    return StreamErrorClassification(
      isWarmupTransient: false,
      isFatal: isFatalStreamError(message),
      logMessage: 'Stream error: $message',
    );
  }
}

/// Resolved serial number plus its source (`usb`, `metadata`, or `none`).
class ResolvedSerial {
  const ResolvedSerial(this.serial, this.source);

  final String serial;

  /// One of `'usb'`, `'metadata'`, or `'none'`.
  final String source;

  bool get isEmpty => serial.isEmpty;
  bool get fromMetadata => source == 'metadata';
}

/// Resolves the device serial number, falling back to Xtherm frame metadata
/// when Android 10+ hides the USB descriptor serial string.
ResolvedSerial resolveDeviceSerial({
  String? usbSerial,
  String? metadataSerial,
}) {
  final String usb = (usbSerial ?? '').trim();
  if (usb.isNotEmpty) return ResolvedSerial(usb, 'usb');
  final String meta = (metadataSerial ?? '').trim();
  if (meta.isNotEmpty) return ResolvedSerial(meta, 'metadata');
  return const ResolvedSerial('', 'none');
}

/// Builds the `device` section of the diagnostics JSON report.
Map<String, Object?> buildDiagnosticsDeviceMap({
  required String usbId,
  required String manufacturer,
  required String product,
  required String usbSerial,
  String? metadataSerial,
}) {
  final ResolvedSerial resolved = resolveDeviceSerial(
    usbSerial: usbSerial,
    metadataSerial: metadataSerial,
  );
  return <String, Object?>{
    'usbId': usbId,
    'manufacturer': manufacturer,
    'product': product,
    'serial': resolved.serial,
    'serialSource': resolved.source,
  };
}

/// Builds the `settings` section of the diagnostics JSON report, including
/// P2 rendering enhancement fields.
Map<String, Object?> buildDiagnosticsSettingsMap({
  required ModelSettings modelSettings,
  required bool shutterCorrection,
  required int? deadPixels,
  required EnhanceMode enhanceMode,
  required double enhanceStrength,
  required double ddeStrength,
  required bool plateauHe,
  required bool shaderLoaded,
}) => <String, Object?>{
  'revision': modelSettings.revision.name,
  'range': modelSettings.range.name,
  'shutterSource': modelSettings.shutterSource.name,
  'shutterOffset': modelSettings.shutterOffset,
  'userOffset': modelSettings.userOffset,
  'shutterCorrection': shutterCorrection,
  'deadPixels': deadPixels,
  'enhanceEnabled': enhanceMode != EnhanceMode.off,
  'enhanceMode': enhanceMode.name,
  'enhanceStrength': enhanceStrength,
  'ddeStrength': ddeStrength,
  'plateauHe': plateauHe,
  'shaderLoaded': shaderLoaded,
};
