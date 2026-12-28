import 'dart:async';
import 'package:camera/camera.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:t2s_thermal/overlay/visible_camera.dart';

class _Delayed extends CameraController {
  _Delayed()
    : super(
        const CameraDescription(
          name: 'fake',
          lensDirection: CameraLensDirection.back,
          sensorOrientation: 90,
        ),
        ResolutionPreset.low,
      );
  final entered = Completer<void>(), ready = Completer<void>();
  int released = 0;
  @override
  Future<void> initialize() {
    entered.complete();
    return ready.future;
  }

  @override
  Future<void> dispose() async {
    released++;
    await super.dispose();
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  for (final action in ['stop', 'dispose', 'failure']) {
    test(
      'pending camera $action releases once and ignores corrupt alignment',
      () async {
        SharedPreferences.setMockInitialValues({
          'overlayAlignment': '{"cx":"invalid"}',
        });
        final camera = _Delayed();
        final visible = VisibleCamera(createController: () async => camera);
        int notifications = 0;
        visible.addListener(() => notifications++);
        final opening = visible.start();
        await camera.entered.future;
        final stopping = action == 'stop' ? visible.stop() : null;
        if (action == 'dispose') visible.dispose();
        final before = notifications;
        if (action == 'failure') {
          camera.ready.completeError(StateError('failed'));
        } else {
          camera.ready.complete();
        }
        await opening;
        await stopping;
        expect(camera.released, 1);
        expect(visible.running, isFalse);
        expect(visible.starting, isFalse);
        expect(visible.calibrated, isNull);
        if (action == 'dispose') {
          expect(notifications, before);
        } else {
          visible.dispose();
        }
      },
    );
  }
}
