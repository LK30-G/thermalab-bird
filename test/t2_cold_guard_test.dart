import 'package:flutter_test/flutter_test.dart';
import 'package:t2s_thermal/probe/t2_cold_guard.dart';

void main() {
  late T2ColdGuard guard;
  late int time;
  setUp(() {
    guard = T2ColdGuard();
    time = 0;
  });
  ColdAction push(
    double mean, {
    int raw = 9980,
    int shutter = 2904,
    bool auto = true,
  }) {
    time += 40;
    return guard.update(
      fpaRaw: raw,
      shutterRaw: shutter,
      mean: mean,
      now: Duration(milliseconds: time),
      allowShutter: auto,
    );
  }

  test('neither a cold module nor warm scene extremes alone trigger', () {
    for (final x in [1621.0, 5500.0, 9441.0]) {
      expect(push(x, raw: 9840), ColdAction.normal);
    }
    expect(push(5600), ColdAction.normal);
    expect(guard.active, isFalse);
  });

  test('only a missing initial high can hold, for at most 160 ms', () {
    for (int i = 0; i < 4; i++) {
      expect(push(1687), ColdAction.hold);
    }
    expect(push(1687), ColdAction.relative);
    expect(guard.highPhase, isFalse);
    expect(push(9448), ColdAction.relative);
    for (int i = 0; i < 8; i++) {
      expect(push(1740), ColdAction.recover);
    }
    guard.resetTemporal();
    expect(guard.active, isTrue);
    expect(push(1740), ColdAction.hold);
  });

  test('cold sky follows jumps even inside the old neutral band', () {
    expect(push(8077), ColdAction.normal);
    expect(push(400), ColdAction.recover);
    for (int i = 0; i < 40; i++) {
      expect(push(8077), ColdAction.relative);
      expect(guard.highPhase, isTrue);
      expect(push(400), ColdAction.recover);
      expect(guard.active, isTrue);
    }
    expect(push(8100, raw: 9918), ColdAction.relative);
    expect(push(4200, raw: 9918), ColdAction.recover);
    expect(push(7800, raw: 9918), ColdAction.relative);
    expect(guard.highPhase, isTrue);
  });

  test('ongoing jumps in the neutral band cannot count as settled', () {
    push(9500);
    push(1500);
    for (int i = 0; i < 40; i++) {
      expect(push(8000, raw: 9916), ColdAction.relative);
      expect(push(4000, raw: 9916), ColdAction.recover);
    }
    expect(guard.active, isTrue);
  });

  test('jump threshold is strict and excludes invalid shutter samples', () {
    expect(push(7600), ColdAction.normal);
    expect(push(4100), ColdAction.normal);
    expect(push(8000, shutter: 3601), ColdAction.normal);
    expect(push(4100), ColdAction.normal);
    expect(push(8000), ColdAction.relative);
    expect(push(400, shutter: 2399), ColdAction.relative);
    expect(push(400), ColdAction.hold);
  });

  test(
    'recovery waits for both the raw boundary and consecutive good frames',
    () async {
      push(1750);
      for (int i = 0; i < 25; i++) {
        expect(push(4500, raw: 9919), ColdAction.relative);
      }
      for (int i = 0; i < 14; i++) {
        expect(push(4500, raw: 9916), ColdAction.relative);
      }
      push(9613, raw: 9921);
      expect(push(4500, raw: 9916), ColdAction.recover);
      for (int i = 1; i < 14; i++) {
        expect(push(4500, raw: 9916), ColdAction.relative);
      }
      expect(push(4500, raw: 9916), ColdAction.shutter);
      await guard.tryShutter(
        Duration(milliseconds: time),
        () async => true,
        () => true,
      );
      // An unchanged register after success must not create a shutter loop.
      for (int i = 0; i < 500; i++) {
        expect(push(4500, raw: 9914), ColdAction.relative);
      }
      expect(push(5532, raw: 9914, shutter: 2942), ColdAction.normal);
      expect(guard.active, isFalse);
    },
  );

  test(
    'honours manual mode, camera corrections and minimum command spacing',
    () async {
      for (final auto in [false, true]) {
        push(1750);
        await guard.tryShutter(
          Duration(milliseconds: time),
          () async => true,
          () => true,
        );
        for (int i = 0; i < (auto ? 30 : 400); i++) {
          expect(push(4380, raw: 9900, auto: auto), ColdAction.relative);
        }
        expect(
          push(5520, raw: 9900, shutter: 2933, auto: auto),
          ColdAction.normal,
        );
      }
    },
  );

  test(
    'failure is paced, rejects reentry and permits manual recovery',
    () async {
      push(1700);
      for (int i = 0; i < 15; i++) {
        push(4500, raw: 9900);
      }
      Future<bool> attempt(bool ok) => guard.tryShutter(
        Duration(milliseconds: time),
        () async {
          expect(
            await guard.tryShutter(Duration.zero, () async => true, () => true),
            isFalse,
          );
          return ok;
        },
        () => true,
      );
      expect(await attempt(false), isFalse);
      expect(guard.shutterFailed, isTrue);
      for (int i = 0; i < 249; i++) {
        expect(push(4500, raw: 9900), ColdAction.relative);
      }
      expect(push(4500, raw: 9900), ColdAction.shutter);
      expect(await attempt(false), isFalse);
      time += 11000;
      expect(push(4500, raw: 9900, auto: false), ColdAction.relative);
      expect(await attempt(true), isTrue);
      expect(guard.shutterFailed, isFalse);
      expect(push(4500, raw: 9900, shutter: 0), ColdAction.relative);
      for (int i = 0; i < 14; i++) {
        expect(push(4500, raw: 9900, shutter: 2950), ColdAction.relative);
      }
      expect(push(4500, raw: 9900, shutter: 2950), ColdAction.normal);
    },
  );

  test('disconnect during transfer cannot confirm a new session', () async {
    push(1700);
    expect(
      await guard.tryShutter(Duration.zero, () async {
        guard.reset();
        push(1700);
        return true;
      }, () => true),
      isFalse,
    );
    for (int i = 0; i < 14; i++) {
      push(4500, raw: 9900);
    }
    expect(push(4500, raw: 9900), ColdAction.shutter);
  });

  test('disconnect drops phase, pending correction and frame holds', () {
    push(1610);
    push(9700);
    guard.reset();
    expect(push(4600, raw: 9900), ColdAction.normal);
    expect(push(1660), ColdAction.hold);
  });
}
