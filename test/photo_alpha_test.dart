import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:t2s_thermal/capture/capture_service.dart';
import 'package:t2s_thermal/render/palette.dart';
import 'package:t2s_thermal/render/scene_painter.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  Future<ui.Image> solid(int color) async {
    final recorder = ui.PictureRecorder();
    ui.Canvas(recorder).drawColor(ui.Color(color), ui.BlendMode.src);
    final picture = recorder.endRecording();
    try {
      return await picture.toImage(4, 3);
    } finally {
      picture.dispose();
    }
  }

  SceneData scene(ui.Image source, ui.Image scalar) => SceneData(
    image: source,
    scalarImage: scalar,
    paletteImage: source,
    overlay: OverlayLayer(
      image: source,
      centerX: .5,
      centerY: .5,
      width: 1,
      mirrored: false,
      blend: false,
      strength: 0,
    ),
    sensorWidth: 4,
    sensorHeight: 3,
    quarterTurns: 0,
    pureView: true,
    palette: Palette.whiteHot,
    scaleLow: 0,
    scaleHigh: 10,
    markers: const [],
    timestamp: DateTime(2026),
  );

  test(
    'transparent first render survives controller frame replacement',
    () async {
      var live = await solid(0xffff0000);
      late SceneData held;
      final sizes = <double>[];
      final png = await withSceneSnapshot(scene(live, live), (snapshot) {
        held = snapshot;
        return renderPhotoPng((side) async {
          sizes.add(side);
          if (side == 1280) {
            live.dispose();
            live = await solid(0xff0000ff);
            return solid(0);
          }
          for (final handle in [
            held.image,
            held.scalarImage!,
            held.paletteImage!,
            held.overlay!.image,
          ]) {
            expect(handle.debugDisposed, isFalse);
          }
          return renderSnapshot(held, ui.Size(side, side * .75));
        });
      });
      live.dispose();
      expect(sizes, [1280, 640]);
      final codec = await ui.instantiateImageCodec(png!);
      final photo = (await codec.getNextFrame()).image;
      final bytes = await photo.toByteData();
      expect(photo.width, 640);
      expect(bytes!.getUint32(4 * (120 * 640 + 160)), 0xff0000ff);
      photo.dispose();
      codec.dispose();
      for (final handle in [
        held.image,
        held.scalarImage!,
        held.paletteImage!,
        held.overlay!.image,
      ]) {
        expect(handle.debugDisposed, isTrue);
      }
    },
  );

  test('failed scalar clone rolls back earlier image handle', () async {
    final source = await solid(0xff000000);
    final invalid = await solid(0)
      ..dispose();
    final before = source.debugGetOpenHandleStackTraces()!.length;
    await expectLater(
      withSceneSnapshot(scene(source, invalid), (_) async {}),
      throwsA(anything),
    );
    expect(source.debugGetOpenHandleStackTraces()!.length, before);
    source.dispose();
  });

  test(
    'transparent PNG retries at 640 and never reaches gallery if still blank',
    () async {
      final sizes = <double>[];
      Future<ui.Image> frame(double side, {bool opaque = false}) async {
        sizes.add(side);
        final recorder = ui.PictureRecorder();
        ui.Canvas(recorder).drawColor(
          ui.Color(opaque ? 0xff000000 : 0x00000000),
          ui.BlendMode.src,
        );
        final picture = recorder.endRecording();
        try {
          return await picture.toImage(16, 12);
        } finally {
          picture.dispose();
        }
      }

      expect(await renderPhotoPng(frame), isNull);
      expect(sizes, [1280, 640]);
      sizes.clear();
      final png = await renderPhotoPng(
        (side) => frame(side, opaque: side == 640),
      );
      expect(png, isNotEmpty);
      expect(sizes, [1280, 640]);
    },
  );
}
