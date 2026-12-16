import 'dart:math' as math;

typedef RearProbeData = Map<Object?, Object?>;

/// Choices are requests. Only a matching, live Camera2 result can promote one.
enum RearZoomStatus {
  physical('Physical'),
  auto('Auto'),
  digital('Digital'),
  unknown('Unverified');

  final String label;
  const RearZoomStatus(this.label);
}

const telephotoSteps = [3, 10];

/// One inventory per Dual session; never persist a guess across firmware/apps.
class RearLensCatalog {
  RearLensCatalog(this.base, this.inventory, this.maximum);

  final RearProbeData base;
  final List<RearProbeData> inventory;
  final num maximum;
  RearProbeData? _main;
  RearProbeData get anchor => _main ?? base;

  static String? hardwareId(RearProbeData lens) =>
      (lens['physical'] ?? lens['id']) as String?;

  static bool _matches(RearProbeData lens, Object? mm) {
    final expected = lens['fixedMm'];
    return mm is num &&
        expected is num &&
        expected > 0 &&
        (mm / expected - 1).abs() <= .03;
  }

  // A telephoto module may have a much smaller sensor than the main camera.
  // Focal length in mm alone cannot determine its field of view.
  static double? _scale(RearProbeData lens) {
    final f = lens['fixedMm'],
        w = lens['sensorWidth'],
        h = lens['sensorHeight'];
    if (f is! num || w is! num || h is! num || f <= 0 || w <= 0 || h <= 0) {
      return null;
    }
    final value = f / math.sqrt(w * w + h * h);
    return value.isFinite && value > 0 ? value : null;
  }

  void observeBase(RearProbeData stats) {
    if (stats['requestZoom'] != 1) return;
    // ACTIVE_PHYSICAL_ID is optional. A unique matching main-camera focal
    // length can shortlist trials, but cannot prove an automatic switch.
    final matches = inventory.where(
      (d) =>
          d['id'] == base['id'] &&
          d['physical'] != null &&
          (stats['active'] == null || d['physical'] == stats['active']) &&
          _matches(d, stats['mm']) &&
          _scale(d) != null,
    );
    if (matches.length == 1) _main = matches.single;
  }

  double? relativeZoom(RearProbeData lens) {
    final main = _scale(anchor), tele = _scale(lens);
    if (main == null || tele == null) return null;
    return tele / main;
  }

  /// Public standalone back cameras first, then children of the current
  /// logical camera. A nominal range only selects *trials*, never evidence.
  List<RearProbeData> candidates(int target, {bool forPreview = true}) {
    if (!telephotoSteps.contains(target)) return const [];
    final result = <RearProbeData>[];
    for (final d in inventory) {
      final child = d['physical'] != null && d['id'] == base['id'];
      final standalone =
          d['physical'] == null &&
          d['logical'] != true &&
          d['id'] != base['id'];
      if (!child && !standalone) continue;
      if (forPreview && d['standard'] != true) continue;
      final scale = relativeZoom(d);
      if (scale != null && (scale / target - 1).abs() <= .18) result.add(d);
    }
    double rank(RearProbeData d) =>
        (relativeZoom(d)! / target - 1).abs() + (d['physical'] == null ? 0 : 1);
    return result..sort((a, b) => rank(a).compareTo(rank(b)));
  }

  /// Call only for advancing capture and texture counters of the current run.
  RearZoomStatus classify(
    int target,
    RearProbeData? pinned,
    RearProbeData stats,
  ) {
    if (stats['requestZoom'] != (pinned == null ? target : 1)) {
      return RearZoomStatus.unknown;
    }
    if (pinned != null) {
      // A logical result may refer to a different sensor from an explicitly
      // bound output. Use only the requested physical result in that case.
      if (stats['openedId'] != pinned['id']) return RearZoomStatus.unknown;
      final mm = stats[pinned['physical'] == null ? 'mm' : 'boundMm'];
      return candidates(target).contains(pinned) && _matches(pinned, mm)
          ? RearZoomStatus.physical
          : RearZoomStatus.unknown;
    }
    if (base['logical'] != true) return RearZoomStatus.digital;
    final active = stats['active'];
    if (active == null) return RearZoomStatus.unknown;
    if (active == hardwareId(anchor) && _matches(anchor, stats['mm'])) {
      return RearZoomStatus.digital;
    }
    for (final d in candidates(target, forPreview: false)) {
      if (active == hardwareId(d) && _matches(d, stats['mm'])) {
        return RearZoomStatus.auto;
      }
    }
    return RearZoomStatus.unknown;
  }
}
