import 'package:flutter_test/flutter_test.dart';
import 'package:material_symbols_icons/symbols.dart';
import 'package:t2s_thermal/app/quick_actions.dart';

void main() {
  test('viewer shortcuts use the selected rounded symbols', () {
    expect(QuickAction.enhanceMode.icon, Symbols.auto_awesome_rounded);
    expect(QuickAction.highlight.icon, Symbols.local_fire_department_rounded);
    expect(QuickAction.plateauHe.icon, Symbols.filter_hdr_rounded);
    expect(QuickAction.dualCamera.icon, Symbols.cameraswitch_rounded);
  });

  test('missing preference defaults to five shortcuts without RAW', () {
    expect(QuickAction.encode(QuickAction.decode(null)), [
      'palette',
      'enhanceMode',
      'plateauHe',
      'crosshair',
      'highlight',
    ]);
  });

  test('shortcut keys round-trip with their configured ordering', () {
    final entries = QuickAction.values.reversed.toList();
    expect(QuickAction.decode(QuickAction.encode(entries)), entries);
  });

  test('primary action accepts every saved enum name and defaults safely', () {
    expect(QuickAction.values, hasLength(13));
    expect(QuickAction.defaultPrimaryAction, QuickAction.palette);
    expect(QuickAction.values.last, QuickAction.rawCapture);
    expect(QuickAction.parsePrimary('dualCamera'), QuickAction.dualCamera);
    expect(QuickAction.decode(['dualCamera']), [QuickAction.dualCamera]);
    for (final action in QuickAction.values) {
      expect(QuickAction.parsePrimary(action.name), action);
    }
    for (final invalid in [
      null,
      'unknown',
      1,
      true,
      ['shutter'],
    ]) {
      expect(QuickAction.parsePrimary(invalid), QuickAction.palette);
    }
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
