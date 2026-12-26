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

  test('alternating cold phases keep high frames without a stale view', () {
    expect(push(1687), ColdAction.relative);
    for (int i = 0; i < 40; i++) {
      expect(push(9448), ColdAction.relative);
      expect(push(9568), ColdAction.relative);
      expect(push(1740), ColdAction.hold);
      expect(push(1664), ColdAction.hold);
    }
    expect(push(1688), ColdAction.hold);
    expect(push(1640), ColdAction.relative);
    expect(push(1660), ColdAction.relative);
    expect(guard.active, isTrue);
  });

  test(
    'recovery waits for both the raw boundary and consecutive good frames',
    () {
      push(1750);
      for (int i = 0; i < 25; i++) {
        expect(push(4500, raw: 9919), ColdAction.relative);
      }
      for (int i = 0; i < 14; i++) {
        expect(push(4500, raw: 9916), ColdAction.relative);
      }
      push(9613, raw: 9921);
      for (int i = 0; i < 14; i++) {
        expect(push(4500, raw: 9916), ColdAction.relative);
      }
      expect(push(4500, raw: 9916), ColdAction.shutter);
      // A failed transfer or unchanged register must not create a shutter loop.
      for (int i = 0; i < 500; i++) {
        expect(push(4500, raw: 9914), ColdAction.relative);
      }
      expect(push(5532, raw: 9914, shutter: 2942), ColdAction.normal);
      expect(guard.active, isFalse);
    },
  );

  test(
    'honours manual mode, camera corrections and minimum command spacing',
    () {
      for (final auto in [false, true]) {
        push(1750);
        guard.shutterSent(Duration(milliseconds: time));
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

  test('disconnect drops phase, pending correction and frame holds', () {
    push(1610);
    push(9700);
    guard.reset();
    expect(push(4600, raw: 9900), ColdAction.normal);
    expect(push(1660), ColdAction.relative);
  });
}
