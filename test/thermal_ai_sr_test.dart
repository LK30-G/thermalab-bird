import 'dart:typed_data';
import 'package:flutter_test/flutter_test.dart';
import 'package:t2s_thermal/render/thermal_ai_sr.dart';

void main() {
  final model = ThermalAiSr(16, 16);
  tearDownAll(model.dispose);
  test('FSRCNN x2 flat centre matches reference on all four phases', () {
    final src = Float32List(256)..fillRange(0, 256, .5);
    final out = model.run(src);
    expect(out.length, 1024);
    for (final i in [528, 529, 560, 561]) {
      expect(out[i], closeTo(.5, .002));
    }
    expect(out[528], closeTo(.49960044, .00001));
  });
  test('FSRCNN step edge is sharper than bilinear, with correct phase', () {
    final src = Float32List.fromList(
      List.generate(256, (i) => i % 16 < 8 ? 0.0 : 1.0),
    );
    final out = model.run(src);
    expect(out[528] - out[527], greaterThan(.5));
    expect(out[527], closeTo(.153821, .00001));
    expect(out[528], closeTo(.843537, .00001));
  });
  test('NaN neighbours filled without changing original mask or data', () {
    final src = Float32List(256)
      ..fillRange(0, 256, .5)
      ..fillRange(120, 125, double.nan);
    final original = Uint8List.fromList(src.buffer.asUint8List());
    final out = model.run(src);
    expect(out.every((v) => v.isFinite), isTrue);
    expect(out[528], closeTo(.5, .002));
    expect(src.buffer.asUint8List(), original);
  });
}
