import 'package:flutter_test/flutter_test.dart';
import 'package:t2s_thermal/t2s/camera_catalog.dart';
import 'package:t2s_thermal/t2s/t2s_frame.dart';
import 'package:t2s_thermal/t2s/temperature_model.dart';

import 't2s_fixture.dart';

void main() {
  group('camera catalog descriptor matching', () {
    test('1514:0001 with DV-DP09 and LG1755 matches V1 + shutter register', () {
      final KnownCamera? c = knownCamera(
        '1514:0001',
        product: 'DV-DP09',
        serial: 'LG1755',
      );
      expect(c, isNotNull);
      expect(c!.name, 'InfiRay T2 (DV-DP09 V1)');
      expect(c.family, CameraFamily.xtherm);
      expect(c.revision, HardwareRevision.v1);
      expect(c.shutterSource, ShutterSource.register);
    });

    test('matches DV-DP09 product alone case-insensitively with whitespace', () {
      final KnownCamera? c = knownCamera(
        ' 1514:0001 ',
        product: '  dv-dp09  ',
        serial: '',
      );
      expect(c, isNotNull);
      expect(c!.revision, HardwareRevision.v1);
      expect(c.shutterSource, ShutterSource.register);
    });

    test('matches LG1755 serial alone case-insensitively with whitespace', () {
      final KnownCamera? c = knownCamera(
        '1514:0001',
        product: 'Unknown',
        serial: ' lg1755 ',
      );
      expect(c, isNotNull);
      expect(c!.revision, HardwareRevision.v1);
      expect(c.shutterSource, ShutterSource.register);
    });

    test('plain 1514:0001 without DV-DP09/LG1755 keeps V2 + FPA behavior', () {
      final KnownCamera? plain = knownCamera('1514:0001');
      expect(plain, isNotNull);
      expect(plain!.name, 'InfiRay T2S+ V2');
      expect(plain.revision, HardwareRevision.v2);
      expect(plain.shutterSource, ShutterSource.fpa);

      final KnownCamera? otherUnit = knownCamera(
        '1514:0001',
        product: 'T2S+',
        serial: 'AB9999',
      );
      expect(otherUnit, isNotNull);
      expect(otherUnit!.name, 'InfiRay T2S+ V2');
      expect(otherUnit.revision, HardwareRevision.v2);
      expect(otherUnit.shutterSource, ShutterSource.fpa);
    });

    test('default shutter source follows hardware revision', () {
      expect(
        defaultShutterSourceFor(HardwareRevision.v1),
        ShutterSource.register,
      );
      expect(
        defaultShutterSourceFor(HardwareRevision.v2),
        ShutterSource.fpa,
      );
    });
  });

  group('metadata physical plausibility fallback', () {
    // Real device metadata from t2s_report_2026-12-09T12-23-34.json (DV-DP09 / LG1755).
    final T2sFrame realDvDp09Frame = T2sFrame.decode(
      buildFrame(
        imageValue: 5636,
        fpaRaw: 9704,
        cal00: 6000,
        shutterRaw: 2936,
        coreRaw: 2971,
        shutterFixRaw: 64000,
        cal01: 0.23469999432563782,
        cal02: 31.179000854492188,
        cal03: -0.000009999999747378752,
        cal04: 0.008200000040233135,
        cal05: 0.675000011920929,
        correction: 0.0,
        reflected: 25.0,
        air: 25.0,
        humidity: 0.44999998807907104,
        emissivity: 0.9800000190734863,
        distance: 1,
        firmware: '2.06.220117',
      ),
      256,
      196,
    )!;

    test('switches V2/FPA to V1 + register on implausible V2 shutter metadata', () {
      final T2sMetadata meta = realDvDp09Frame.meta!;
      expect(meta.shutterTempV1, closeTo(20.45, 0.01));
      expect(meta.shutterTempV2, closeTo(-73.04, 0.01));

      const ModelSettings initial = ModelSettings(
        revision: HardwareRevision.v2,
        shutterSource: ShutterSource.fpa,
      );
      final ModelSettings? next = checkMetadataV1Fallback(meta, initial);
      expect(next, isNotNull);
      expect(next!.revision, HardwareRevision.v1);
      expect(next.shutterSource, ShutterSource.register);

      // Verify the corrected model matches the real room-temperature measurement.
      final TemperatureTable v1Table = TemperatureTable.build(
        meta,
        realDvDp09Frame.profile!,
        next,
      );
      final TemperatureTable v2Table = TemperatureTable.build(
        meta,
        realDvDp09Frame.profile!,
        initial,
      );
      expect(v1Table.lookup(5636), closeTo(17.35, 0.05));
      expect(v2Table.lookup(5636), closeTo(-14.54, 0.05));
    });

    test('does not false-trigger on normal V2 metadata', () {
      final T2sMetadata normalV2 = T2sFrame.decode(
        buildFrame(shutterRaw: 451, shutterFixRaw: 0),
        256,
        196,
      )!.meta!;
      expect(normalV2.shutterTempV2, closeTo(28.1875, 0.01));
      expect(normalV2.shutterTempV1, lessThan(-200));

      const ModelSettings initial = ModelSettings(
        revision: HardwareRevision.v2,
        shutterSource: ShutterSource.fpa,
      );
      expect(checkMetadataV1Fallback(normalV2, initial), isNull);
    });

    test('does not false-trigger on zeroed pre-raw-mode metadata', () {
      final T2sMetadata zeroMeta = T2sFrame.decode(
        buildFrame(shutterRaw: 0, shutterFixRaw: 0),
        256,
        196,
      )!.meta!;
      const ModelSettings initial = ModelSettings(
        revision: HardwareRevision.v2,
        shutterSource: ShutterSource.fpa,
      );
      expect(checkMetadataV1Fallback(zeroMeta, initial), isNull);
    });

    test('respects manual overrides and single-shot guard', () {
      final T2sMetadata meta = realDvDp09Frame.meta!;
      const ModelSettings v2Fpa = ModelSettings(
        revision: HardwareRevision.v2,
        shutterSource: ShutterSource.fpa,
      );

      expect(
        checkMetadataV1Fallback(meta, v2Fpa, manualRevision: true),
        isNull,
      );
      expect(
        checkMetadataV1Fallback(meta, v2Fpa, manualShutterSource: true),
        isNull,
      );
      expect(
        checkMetadataV1Fallback(meta, v2Fpa, alreadyTriggered: true),
        isNull,
      );
      expect(
        checkMetadataV1Fallback(
          meta,
          const ModelSettings(
            revision: HardwareRevision.v1,
            shutterSource: ShutterSource.fpa,
          ),
        ),
        isNull,
      );
    });
  });
}
