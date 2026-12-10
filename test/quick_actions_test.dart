import 'package:flutter_test/flutter_test.dart';
import 'package:t2s_thermal/app/quick_actions.dart';

void main() {
  test('missing preference defaults to the first four shortcuts', () {
    expect(QuickAction.encode(QuickAction.decode(null)), [
      'palette',
      'enhanceMode',
      'plateauHe',
      'crosshair',
    ]);
  });

  test('shortcut keys round-trip with their configured ordering', () {
    final entries = QuickAction.values.reversed.toList();
    expect(QuickAction.decode(QuickAction.encode(entries)), entries);
  });

  test('unknown, duplicate and empty preferences are safe', () {
    expect(
      QuickAction.decode(['unknown', 'fixedScale', 'fixedScale', 'palette']),
      [QuickAction.fixedScale, QuickAction.palette],
    );
    expect(QuickAction.decode([]), isEmpty);
    expect(QuickAction.decode(['unknown']), isEmpty);
    expect(QuickAction.encode([]), isEmpty);
  });
}
