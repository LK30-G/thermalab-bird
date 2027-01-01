// DV-DP09 V1 only. On this module fpaRaw increases as it cools. Keep the
// decision in sensor units: the decoded FPA number isn't ambient temperature.
enum ColdAction { normal, relative, recover, hold, shutter }

class T2ColdGuard {
  static const coldStart = 9920;
  static const _warm = 9916;
  static const maxHold = Duration(milliseconds: 160);
  static const _stableFrames = 15;

  bool get active => _reference != null;
  int? _reference;
  Duration? _lastHigh, _waitingSince, _previousTime;
  double? _previousMean;
  bool _highPhase = false;
  bool get highPhase => _highPhase;

  Duration? _lastShutter;
  int _stable = 0;
  bool _sawLow = false;
  bool _sent = false;
  bool _sending = false;
  int _epoch = 0;
  bool shutterFailed = false;

  void resetTemporal() {
    _previousTime = _lastHigh = _waitingSince = null;
    _previousMean = null;
    _highPhase = false;
    _stable = 0;
  }

  void reset({bool disconnected = true}) {
    _epoch++;
    _sending = false;
    shutterFailed = false;
    _reference = null;
    resetTemporal();
    if (disconnected) _lastShutter = null;
    _sawLow = false;
    _sent = false;
  }

  bool get sending => _sending;
  Future<bool> tryShutter(
    Duration now,
    Future<bool> Function() send,
    bool Function() current,
  ) async {
    if (_sending || !current()) return false;
    final epoch = _epoch;
    _sending = true;
    _lastShutter = now;
    try {
      final ok = await send();
      if (epoch != _epoch || !current()) return false;
      shutterFailed = active && !ok;
      if (active && _stable >= _stableFrames) _sent = ok;
      return ok;
    } finally {
      if (epoch == _epoch) _sending = false;
    }
  }

  ColdAction update({
    required int fpaRaw,
    required int shutterRaw,
    required double mean,
    int? fpaAverage,
    required Duration now,
    required bool allowShutter,
  }) {
    if ((!active && fpaRaw < coldStart) ||
        shutterRaw < 2400 ||
        shutterRaw > 3600) {
      resetTemporal();
      return active ? ColdAction.relative : ColdAction.normal;
    }
    final previous = _previousTime;
    final jump = mean - (_previousMean ?? mean);
    _previousMean = mean;
    _previousTime = now;
    // A canopy can put even the first high frame below 8200. Before
    // a pair exists, corroborate it with the FPA average in telemetry.
    final low = jump < -3500 || mean < 3100;
    _highPhase =
        !low &&
        (jump > 3500 ||
            mean > 8200 ||
            (fpaRaw >= coldStart &&
                (previous == null || _lastHigh != null) &&
                mean > 3100 + 3500 &&
                (fpaAverage ?? 0) > 8200));
    if (!active && !low && !highPhase) return ColdAction.normal;

    // The first settled warm frame may itself be a large downward jump.
    // Count it toward shutter recovery without replacing the old register.
    final settling =
        active &&
        fpaRaw <= _warm &&
        mean >= 3100 &&
        mean <= 8200 &&
        (jump.abs() <= 3500 || _stable == 0);
    if ((low || highPhase) && !settling) {
      _stable = 0;
      _reference = shutterRaw;
      _sawLow |= low;
    } else if (settling) {
      _stable++;
      if (_stable >= _stableFrames) {
        // A camera-initiated correction may already have done the work.
        if (!_sawLow || shutterRaw != _reference) {
          reset(disconnected: false);
          return ColdAction.normal;
        }
        if (allowShutter &&
            !_sending &&
            !_sent &&
            (_lastShutter == null ||
                now - _lastShutter! >= const Duration(seconds: 10))) {
          return ColdAction.shutter;
        }
      }
    } else {
      _stable = 0;
    }
    if (highPhase) {
      _lastHigh = now;
      _waitingSince = null;
    } else if (low) {
      // A falling edge also identifies a previously ambiguous high frame.
      if (jump < -3500) _lastHigh ??= previous;
      if (_lastHigh != null) return ColdAction.recover;
      _waitingSince ??= now;
      if (now - _waitingSince! < maxHold) return ColdAction.hold;
    } else {
      _lastHigh = _waitingSince = null;
    }
    return ColdAction.relative;
  }
}
