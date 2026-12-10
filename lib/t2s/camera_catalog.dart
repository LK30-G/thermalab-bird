// Known cameras and the automatic choice of protocol and video mode.

import 't2s_frame.dart';
import 'temperature_model.dart';

/// A camera model recognised by its USB vendor:product ID (and optionally
/// product/serial descriptors when multiple hardware revisions share a VID:PID).
class KnownCamera {
  const KnownCamera(
    this.usbId,
    this.name,
    this.family, {
    this.revision,
    this.shutterSource,
    this.product,
    this.serial,
  });

  /// `vvvv:pppp` in lower-case hex.
  final String usbId;
  final String name;
  final CameraFamily family;

  /// Xtherm hardware revision when known from the ID; null means it is
  /// detected from the picture.
  final HardwareRevision? revision;

  /// Default shutter temperature source when known from the catalogue.
  final ShutterSource? shutterSource;

  /// Optional USB product descriptor to disambiguate hardware sharing a VID:PID
  /// (matched trimmed and case-insensitively).
  final String? product;

  /// Optional USB serial number to disambiguate hardware sharing a VID:PID
  /// (matched trimmed and case-insensitively).
  final String? serial;
}

const List<KnownCamera> kKnownCameras = <KnownCamera>[
  KnownCamera(
    '04b4:0100',
    'InfiRay T2S+ V2',
    CameraFamily.xtherm,
    revision: HardwareRevision.v2,
    shutterSource: ShutterSource.fpa,
  ),
  KnownCamera(
    '1514:0001',
    'InfiRay T2 (DV-DP09 V1)',
    CameraFamily.xtherm,
    revision: HardwareRevision.v1,
    shutterSource: ShutterSource.register,
    product: 'DV-DP09',
  ),
  KnownCamera(
    '1514:0001',
    'InfiRay T2 (DV-DP09 V1)',
    CameraFamily.xtherm,
    revision: HardwareRevision.v1,
    shutterSource: ShutterSource.register,
    serial: 'LG1755',
  ),
  KnownCamera(
    '1514:0001',
    'InfiRay T2S+ V2',
    CameraFamily.xtherm,
    revision: HardwareRevision.v2,
    shutterSource: ShutterSource.fpa,
  ),
  KnownCamera(
    '3474:6002',
    'Xtherm II T2S+',
    CameraFamily.xtherm,
    revision: HardwareRevision.v2,
    shutterSource: ShutterSource.fpa,
  ),
  // Realtek bridge used by InfiRay's Tiny1-C modules.
  KnownCamera('0bda:5830', 'InfiRay P2 Pro / Topdon TC001', CameraFamily.tiny1c),
];

String _normalizeDescriptor(String? value) => (value ?? '').trim().toLowerCase();

/// Matches a USB device against [kKnownCameras], preferring more specific
/// entries (matching [serial] and/or [product]) over generic VID:PID entries.
KnownCamera? knownCamera(
  String usbId, {
  String? product,
  String? serial,
}) {
  final String id = _normalizeDescriptor(usbId);
  final String prod = _normalizeDescriptor(product);
  final String ser = _normalizeDescriptor(serial);
  KnownCamera? best;
  int bestScore = -1;
  for (final KnownCamera c in kKnownCameras) {
    if (_normalizeDescriptor(c.usbId) != id) continue;
    if (c.product != null && _normalizeDescriptor(c.product) != prod) continue;
    if (c.serial != null && _normalizeDescriptor(c.serial) != ser) continue;
    final int score = (c.serial != null ? 2 : 0) + (c.product != null ? 1 : 0);
    if (score > bestScore) {
      best = c;
      bestScore = score;
    }
  }
  return best;
}

/// Default shutter temperature source for an Xtherm hardware [revision].
ShutterSource defaultShutterSourceFor(HardwareRevision revision) =>
    revision == HardwareRevision.v1
    ? ShutterSource.register
    : ShutterSource.fpa;

/// Plausibility bounds (°C) used to detect V1 Xtherm metadata that was
/// initially interpreted with V2 settings.
const double kPlausibleShutterV2MinC = -40.0;
const double kPlausibleShutterV2MaxC = 120.0;
const double kPlausibleShutterV1MinC = -20.0;
const double kPlausibleShutterV1MaxC = 85.0;

/// Checks whether Xtherm frame [meta] strongly indicates V1 hardware when
/// [current] is still configured as V2.
///
/// Returns updated [ModelSettings] (`v1` + `register`) when the V2 shutter
/// temperature is physically implausible (`< -40 °C` or `> 120 °C`) while the
/// V1 shutter temperature sits within a plausible operating range
/// (`-20 °C .. 85 °C`), or `null` when no fallback should occur.
ModelSettings? checkMetadataV1Fallback(
  T2sMetadata meta,
  ModelSettings current, {
  bool manualRevision = false,
  bool manualShutterSource = false,
  bool alreadyTriggered = false,
}) {
  if (alreadyTriggered || manualRevision || manualShutterSource) return null;
  if (current.revision != HardwareRevision.v2) return null;
  final double v2 = meta.shutterTempV2;
  final double v1 = meta.shutterTempV1;
  if (!v2.isFinite || !v1.isFinite) return null;
  final bool v2Implausible =
      v2 < kPlausibleShutterV2MinC || v2 > kPlausibleShutterV2MaxC;
  final bool v1Plausible =
      v1 >= kPlausibleShutterV1MinC && v1 <= kPlausibleShutterV1MaxC;
  if (!v2Implausible || !v1Plausible) return null;
  return current.copyWith(
    revision: HardwareRevision.v1,
    shutterSource: ShutterSource.register,
  );
}

/// A video mode as offered by the camera (format name, size).
class OfferedMode {
  const OfferedMode(this.formatName, this.width, this.height, this.index);

  final String formatName;
  final int width;
  final int height;

  /// Position in the camera's mode list.
  final int index;

  bool get uncompressed {
    final String f = formatName.toUpperCase();
    return f != 'MJPEG' && f != 'H264';
  }
}

/// Result of [chooseStream].
class StreamChoice {
  const StreamChoice(this.family, this.modeIndex, this.reason);

  final CameraFamily family;
  final int modeIndex;
  final String reason;
}

/// Image sizes of the Xtherm line; the stream adds 4 metadata rows.
const List<(int, int)> _xthermImages = <(int, int)>[
  (256, 192),
  (384, 288),
  (640, 512),
  (240, 180),
];

/// Image sizes of Tiny1-C style modules; the stream is twice as high.
const List<(int, int)> _tiny1cImages = <(int, int)>[
  (256, 192),
  (160, 120),
  (384, 288),
];

/// Picks protocol and video mode: a known USB ID decides the family, and
/// the characteristic stream sizes decide otherwise.
StreamChoice? chooseStream(List<OfferedMode> modes, KnownCamera? known) {
  final List<OfferedMode> raw = modes.where((OfferedMode m) => m.uncompressed).toList();
  OfferedMode? find(int w, int h) {
    for (final OfferedMode m in raw) {
      if (m.width == w && m.height == h) return m;
    }
    return null;
  }

  StreamChoice? xtherm(String why) {
    for (final (int w, int h) in _xthermImages) {
      final OfferedMode? m = find(w, h + 4);
      if (m != null) {
        return StreamChoice(CameraFamily.xtherm, m.index, '$why, ${w}x${h + 4} stream');
      }
    }
    return null;
  }

  StreamChoice? tiny1c(String why) {
    for (final (int w, int h) in _tiny1cImages) {
      final OfferedMode? m = find(w, h * 2);
      if (m != null) {
        return StreamChoice(CameraFamily.tiny1c, m.index, '$why, ${w}x${h * 2} stream');
      }
    }
    return null;
  }

  if (known != null) {
    final String why = 'known camera ${known.name}';
    final StreamChoice? c =
        known.family == CameraFamily.tiny1c ? tiny1c(why) : xtherm(why);
    if (c != null) return c;
  }
  return xtherm('stream with 4 metadata rows') ??
      tiny1c('stream of two equal halves');
}
