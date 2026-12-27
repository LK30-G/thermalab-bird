import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:t2s_thermal/capture/capture_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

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
