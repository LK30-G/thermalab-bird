// Run from the repository root with dart run tool/check_cold_recovery.dart.
// For repeatable timings: dart compile exe tool/check_cold_recovery.dart -o build/check_cold
import 'dart:io';
import 'dart:typed_data';

import 'package:t2s_thermal/probe/t2_cold_guard.dart';
import 'package:t2s_thermal/probe/t2_cold_recoverer.dart';
import 'package:t2s_thermal/t2s/t2s_frame.dart';

void main() {
  const dir = 'docs/diagnostics/2027-01-01-cold-field-raw';
  for (final (name, id, count) in [
    ('09:41', '1798767657227746', 123),
    ('09:50', '1798768231978048', 125),
  ]) {
    final file = File('$dir/thermal_$id.rawseq');
    if (!file.existsSync()) {
      stdout.writeln('Skipping missing ${file.path}');
      continue;
    }
    check(name, file.readAsBytesSync(), count);
  }
}

void check(String name, Uint8List data, int expected) {
  final bytes = ByteData.sublistView(data);
  if (String.fromCharCodes(data.take(4)) != 'TBR1' ||
      bytes.getUint16(4, Endian.little) != 256 ||
      bytes.getUint16(6, Endian.little) != 196) {
    throw FormatException('Unexpected TBR1 header');
  }
  final guard = T2ColdGuard();
  final recovery = T2ColdRecoverer();
  const size = 256 * 192;
  final lastHigh = Uint16List(size), lastShown = Uint16List(size);
  int lows = 0, highs = 0, rawError = 0, shownError = 0;
  int clipped = 0, clipError = 0, black = 0, invalid = 0;
  double worstClipDrop = 0;
  double rawJump = 0, shownJump = 0, lastRawMean = 0, lastShownMean = 0;
  final us = <int>[];
  final clock = Stopwatch();
  for (int pos = 8; pos < data.length;) {
    final time = bytes.getInt64(pos, Endian.little);
    final length = bytes.getUint32(pos + 16, Endian.little);
    pos += 20;
    if (length != 256 * 196 * 2) throw FormatException('Bad payload');
    final payload = Uint8List.sublistView(data, pos, pos + length);
    pos += length;
    final frame = T2sFrame.decode(payload, 256, 196)!;
    final raw = frame.counts, meta = frame.meta!;
    clock
      ..reset()
      ..start();
    int sum = 0, n = 0;
    for (int i = 0; i < size; i += 61) {
      sum += raw[i];
      n++;
    }
    final action = guard.update(
      fpaRaw: meta.fpaRaw,
      shutterRaw: meta.shutterRaw,
      fpaAverage: meta.fpaAverage,
      mean: sum / n,
      now: Duration(microseconds: time),
      allowShutter: false,
    );
    // Both clips have well separated phases. Missing UVC frames make
    // frame-index parity an unreliable ground truth.
    final low = sum / n < 4000;
    if (!guard.active ||
        guard.highPhase == low ||
        action != (low ? ColdAction.recover : ColdAction.relative)) {
      throw StateError('$name frame ${us.length} phase mismatch: $action');
    }
    final shown = low ? recovery.low(raw) : recovery.high(raw);
    clock.stop();
    us.add(clock.elapsedMicroseconds);
    if (low) {
      lows++;
      int zeros = 0, drop = 0;
      for (int i = 0; i < size; i++) {
        rawError += (raw[i] - lastHigh[i]).abs();
        final delta = (shown[i] - lastShown[i]).abs();
        shownError += delta;
        if (raw[i] <= 25) invalid++;
        if (raw[i] == 0) {
          zeros++;
          drop += lastShown[i] - shown[i];
          clipped++;
          clipError += delta;
          if (shown[i] == 0) black++;
        }
      }
      if (zeros > 0 && drop / zeros > worstClipDrop) {
        worstClipDrop = drop / zeros;
      }
    } else {
      final rawMean = raw.reduce((a, b) => a + b) / size;
      final shownMean = shown.reduce((a, b) => a + b) / size;
      if (highs > 0) {
        rawJump += (rawMean - lastRawMean).abs();
        shownJump += (shownMean - lastShownMean).abs();
      }
      lastRawMean = rawMean;
      lastShownMean = shownMean;
      lastHigh.setAll(0, raw);
      lastShown.setAll(0, shown);
      highs++;
    }
    for (int i = 0; i < length; i++) {
      if (frame.rawBytes[i] != payload[i]) throw StateError('RAW mutated');
    }
  }
  us.sort();
  String fmt(num value) => value.toStringAsFixed(2);
  stdout.writeln(
    '$name ${us.length} frames ($highs high, $lows low), '
    'low vs preceding high MAE ${fmt(rawError / lows / size)} -> ${fmt(shownError / lows / size)}, '
    'high-to-high mean absolute DC step ${fmt(rawJump / (highs - 1))} -> ${fmt(shownJump / (highs - 1))}, '
    'raw<=25 ${fmt(100 * invalid / lows / size)}%, '
    'clipped $clipped (${fmt(100 * clipped / lows / size)}%, worst mean drop ${fmt(worstClipDrop)}, black $black, MAE ${clipped == 0 ? "-" : fmt(clipError / clipped)}), '
    'guard+recovery mean/p95/max ms ${fmt(us.reduce((a, b) => a + b) / us.length / 1000)}/'
    '${fmt(us[(us.length * .95).ceil() - 1] / 1000)}/${fmt(us.last / 1000)}',
  );
  if (us.length != expected ||
      lows == 0 ||
      shownError >= rawError * .02 ||
      shownJump >= rawJump * .25 ||
      black != 0 ||
      worstClipDrop > 50 ||
      (name == '09:50' && (clipped == 0 || clipError / clipped > 100))) {
    throw StateError('Cold recovery regression in $name');
  }
}
