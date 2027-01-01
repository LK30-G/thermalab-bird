import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:t2s_thermal/probe/t2_cold_recoverer.dart';

const size = 256 * 192;
const mid = T2ColdRecoverer.center;
Uint16List flat(int level) => Uint16List(size)..fillRange(0, size, level);

void main() {
  test('learns quartic shading, ROIC stripes and bounded pixel offsets', () {
    final recovery = T2ColdRecoverer();
    final high = flat(9300), low = flat(1600);
    for (int i = 0; i < size; i++) {
      final col = i % 256, row = i ~/ 256;
      final x = col * 2 / 255 - 1, y = row * 2 / 191 - 1;
      final shade =
          90 * x * y +
          130 * x * x * y * y -
          84 * y * y * y +
          55 * x * x * x * x;
      final stripes = (col.isEven ? 18 : -18) + (row % 7 - 3) * 7;
      final noise = (i * 31 % 83) - 41;
      high[i] += (x * 250 + y * 170).round();
      low[i] = high[i] - 7700 - shade.round() - stripes - noise;
    }
    final original = Uint16List.fromList(low);
    final reference = Uint16List.fromList(recovery.high(high));
    double error(Uint16List shown) {
      int sum = 0;
      for (int i = 0; i < size; i++) {
        sum += (shown[i] - reference[i]).abs();
      }
      return sum / size;
    }

    final first = error(recovery.low(low));
    expect(first, lessThan(15));
    expect(recovery.calSteps, 1);
    for (int frame = 0; frame < 24; frame++) {
      final dc = frame.isEven ? 180 : -180;
      for (int i = 0; i < size; i++) {
        high[i] += dc;
      }
      recovery.high(high);
      recovery.low(low);
    }
    expect(recovery.calSteps, 25);
    expect(error(recovery.low(low)), lessThan(first * .45));
    expect(low, orderedEquals(original));
  });

  test('clipped sky uses its high bound and removes a departing warm edge', () {
    final recovery = T2ColdRecoverer();
    final high = flat(8100), low = flat(400);
    // A branch at pixel 0 has left. Its neighbour was already cold sky.
    high[0] = 8500;
    high[1] = 7450;
    high[2] = 7400;
    low[0] = low[1] = low[2] = 0;
    low[3] = 14;
    high[3] = 7500;
    recovery.high(high);
    final shown = recovery.low(low);
    expect(shown[0], mid - 650);
    expect(shown[1], mid - 650);
    expect(shown[2], mid - 700);
    expect(shown[3], closeTo(mid - 493, 20));
    expect(shown[1000], closeTo(mid, 3));
    expect(low[0], 0);
    expect(high[0], 8500);
  });

  test(
    'fully clipped input has no DC support and cannot poison calibration',
    () {
      final r = T2ColdRecoverer();
      final high = flat(8000)..[24] = 8300;
      r.high(high);
      expect(r.low(flat(0))[24], mid + 300);
      r.high(high);
      expect(r.calSteps, 0);
      r.low(flat(400));
      expect(r.calSteps, 1);
    },
  );

  test('micro NR attenuates noise but follows a moving edge in one frame', () {
    final r = T2ColdRecoverer();
    r.high(flat(9000));
    final shifted = flat(9190);
    shifted[2000] += 5;
    shifted[3000] += 5;
    shifted[3001] += 240;
    final shown = r.high(shifted);
    expect(shown[2000], mid + 1);
    expect(shown[3000], mid + 5);
    expect(shown[3001], mid + 240);
    expect(r.high(flat(9000))[3001], mid);
  });

  test('motion gate excludes a displaced hot point from centred learning', () {
    final r = T2ColdRecoverer();
    final high = flat(9000), low = flat(1300);
    r.high(high);
    r.low(low);
    r.high(high);
    for (int i = 0; i < 8; i++) {
      low[501] = 1500;
      expect(r.low(low)[501], closeTo(mid + 200, 3));
      high[501] = i.isEven ? 9350 : 9000;
      r.high(high);
    }
    low[501] = 1300;
    expect(r.low(low)[501], closeTo(mid, 3));
  });

  test(
    'interruptions retire pending samples and NR only, reset forgets all',
    () {
      final r = T2ColdRecoverer();
      final high = flat(9000), low = flat(1300);
      r.high(high);
      r.low(low);
      r.resetTemporal();
      final other = flat(8000)..[123] += 5;
      expect(r.high(other)[123], mid + 5);
      expect(r.calSteps, 1);
      r.low(flat(300));
      expect(r.calSteps, 1);
      r.high(other);
      expect(r.calSteps, 2);
      r.reset();
      expect(r.calSteps, 0);
      final fresh = T2ColdRecoverer();
      expect(r.high(high), orderedEquals(fresh.high(high)));
      expect(r.low(low), orderedEquals(fresh.low(low)));
    },
  );
}
