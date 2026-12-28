// DV-DP09 V1 only. On this module fpaRaw increases as it cools. Keep the
// decision in sensor units: the decoded FPA number isn't ambient temperature.
enum ColdAction { normal, relative, hold, shutter }

class T2ColdGuard {
  static const coldStart = 9920;
  static const _warm = 9916;
  static const maxHold = Duration(milliseconds: 160);
  static const _stableFrames = 15;

  bool get active => _reference != null;
  int? _reference;
  Duration? _lastHigh;
  Duration? _lastShutter;
  int _stable = 0;
  bool _sawLow = false;
  bool _sent = false;
  bool _sending = false;
  int _epoch = 0;
  bool shutterFailed = false;

  void reset({bool disconnected = true}) {
    _epoch++;
    _sending = false;
    shutterFailed = false;
    _reference = null;
    _lastHigh = null;
    if (disconnected) _lastShutter = null;
    _stable = 0;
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
    required Duration now,
    required bool allowShutter,
  }) {
    // Observed groups near 1,700 and 9,500, vs 4,300–6,000 after warming.
    // Don't classify a warm scene, or a cold sensor alone, as flicker.
    final low = mean < 3100;
    final high = mean > 8200;
    final extreme = low || high;
    if (!active && (fpaRaw < coldStart || !extreme)) return ColdAction.normal;

    if (active && (shutterRaw < 2400 || shutterRaw > 3600)) {
      _stable = 0;
      return ColdAction.relative;
    }
    if (extreme) {
      _stable = 0;
      _reference = shutterRaw;
      _sawLow |= low;
      // The two phases also have *different spatial shading*. Retain the
      // high phase during fast alternation. Never wait indefinitely for it.
      if (high) _lastHigh = now;
      if (low && _lastHigh != null && now - _lastHigh! < maxHold) {
        return ColdAction.hold;
      }
    } else if (fpaRaw <= _warm) {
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
    return ColdAction.relative;
  }
}
