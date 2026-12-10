import 'package:flutter_test/flutter_test.dart';
import 'package:t2s_thermal/render/scene_layout.dart';

void main() {
  test('layout survives a JSON round trip', () {
    const SceneLayout l = SceneLayout(
      showClock: false,
      showHottest: false,
      clockPos: Offset(0.25, 0),
      scalePos: Offset(0, 0.75),
    );
    final SceneLayout back = SceneLayout.fromJson(l.toJson());
    expect(back.showClock, isFalse);
    expect(back.showHottest, isFalse);
    expect(back.showScale, isTrue);
    expect(back.clockPos, const Offset(0.25, 0));
    expect(back.scalePos, const Offset(0, 0.75));
  });

  test('partial updates from the browser keep the other values', () {
    const SceneLayout base = SceneLayout(clockPos: Offset(1, 0));
    final SceneLayout l = SceneLayout.fromJson(<String, dynamic>{
      'showColdest': false,
    }, base);
    expect(l.showColdest, isFalse);
    expect(l.showCentre, isTrue);
    expect(l.clockPos, const Offset(1, 0));
  });

  test('crosshair visibility and sensor coordinates round trip', () {
    const layout = SceneLayout(
      showCrosshair: true,
      crosshairPos: Offset(0.6, 0.35),
      showCrosshairTemp: false,
    );
    final loaded = SceneLayout.fromJson(layout.toJson());
    expect(loaded.showCrosshair, isTrue);
    expect(loaded.showCentre, isTrue);
    expect(loaded.showCrosshairTemp, isFalse);
    expect(loaded.crosshairPos, const Offset(0.6, 0.35));
  });

  test('out-of-range crosshair positions are clamped', () {
    final loaded = SceneLayout.fromJson({
      'crosshairX': -0.2,
      'crosshairY': 1.7,
    });
    expect(loaded.crosshairPos, const Offset(0, 1));
    final updated = loaded.copyWith(crosshairPos: const Offset(2, -2));
    expect(updated.crosshairPos, const Offset(1, 0));
    expect(updated.toJson()['crosshairX'], 1.0);
    expect(updated.toJson()['crosshairY'], 0.0);
  });

  test(
    'legacy and partial JSON preserve crosshair defaults or prior calibration',
    () {
      expect(const SceneLayout().showCrosshair, isTrue);
      expect(const SceneLayout().showCrosshairTemp, isTrue);
      final legacy = SceneLayout.fromJson({
        'showClock': false,
        'clockX': 0.25,
        'showCentre': false,
      });
      expect(legacy.toJson()['showCentre'], isFalse);
      expect(
        SceneLayout.fromJson({
          'showCrosshair': true,
          'showCentre': false,
        }).showCrosshair,
        isTrue,
      );
      expect(legacy.showClock, isFalse);
      expect(legacy.clockPos.dx, 0.25);
      expect(legacy.showCrosshair, isFalse);
      expect(legacy.crosshairPos, const Offset(0.5, 0.5));
      final updated = SceneLayout.fromJson(
        {'showScale': false, 'crosshairY': 'invalid'},
        legacy.copyWith(
          showCrosshair: true,
          crosshairPos: const Offset(0.6, 0.4),
        ),
      );
      expect(updated.showScale, isFalse);
      expect(updated.showCrosshair, isTrue);
      expect(updated.crosshairPos, const Offset(0.6, 0.4));
    },
  );

  test('the former timestamp corners map to positions', () {
    expect(SceneLayout.fromTimestampCorner(0).clockPos, Offset.zero);
    expect(SceneLayout.fromTimestampCorner(1).clockPos, const Offset(1, 0));
    expect(SceneLayout.fromTimestampCorner(2).clockPos, const Offset(0, 1));
    expect(SceneLayout.fromTimestampCorner(3).clockPos, const Offset(1, 1));
  });

  test('dragging snaps to edges and centre', () {
    expect(snapFraction(0.02), 0);
    expect(snapFraction(0.97), 1);
    expect(snapFraction(0.52), 0.5);
    expect(snapFraction(0.3), 0.3);
    expect(snapFraction(1.4), 1);
  });
}
