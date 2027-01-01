import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:t2s_thermal/capture/raw_capture.dart';

import 't2s_fixture.dart';

void main() {
  late Directory dir;
  late RawCapture raw;
  setUp(() {
    dir = Directory.systemTemp.createTempSync('raw-test');
    raw = RawCapture(directory: () async => dir);
  });
  tearDown(() async {
    await raw.stop();
    dir.deleteSync(recursive: true);
  });

  void add(int n) {
    raw.add(
      (
        micros: 1700000000000000 + n * 40000,
        sequence: n,
        bytes: buildFrame(imageValue: 5000 + n, shutterRaw: 2800 + n),
      ),
      256,
      196,
      {'filter': 'test'},
    );
  }

  for (final count in [1, 4, 151]) {
    test(
      'round trip $count RAW frames including telemetry, capped at 150',
      () async {
        expect(raw.start(connected: true, sequence: count > 1), isTrue);
        expect(raw.start(connected: true, sequence: false), isFalse);
        for (int i = 0; i < count; i++) {
          add(i);
        }
        expect(raw.accepting, count == 4);
        await raw.stop();
        expect(raw.error, isNull);
        final file = File(raw.last!.path);
        expect(file.path, endsWith(count == 1 ? '.raw' : '.rawseq'));
        final frames = await RawCapture.read(file);
        expect(frames.length, count.clamp(1, 150));
        for (final f in frames.indexed) {
          expect(f.$2.sequence, f.$1);
          expect(f.$2.micros, 1700000000000000 + f.$1 * 40000);
          expect(
            f.$2.bytes,
            buildFrame(imageValue: 5000 + f.$1, shutterRaw: 2800 + f.$1),
          );
        }
        final handle = await file.open(mode: FileMode.append);
        await handle.truncate(await handle.length() - 1);
        await handle.close();
        await expectLater(RawCapture.read(file), throwsFormatException);
      },
    );
  }

  testWidgets('five second deadline stops even without a new frame', (
    tester,
  ) async {
    final storage = Completer<Directory>();
    final capture = RawCapture(directory: () => storage.future);
    capture.start(connected: true, sequence: true);
    await tester.pump(const Duration(milliseconds: 4999));
    expect(capture.recording, isTrue);
    await tester.pump(const Duration(milliseconds: 1));
    expect(capture.recording, isFalse);
    storage.completeError(FileSystemException('storage unavailable'));
    await tester.pump();
    expect(capture.busy, isFalse);
    capture.dispose();
  });

  test('dispose seals queued frames before storage opens', () async {
    raw.start(connected: true, sequence: true);
    add(1);
    add(2);
    raw.dispose();
    add(3);
    await raw.stop();
    expect((await RawCapture.read(File(raw.last!.path))).length, 2);
  });

  test('disconnect before first frame cleans up both files', () async {
    raw.start(connected: true, sequence: true);
    await raw.stop();
    expect(raw.error, isNotNull);
    expect(dir.listSync(), isEmpty);
  });

  test('bad frame dimensions fail cleanly and allow another take', () async {
    raw.start(connected: true, sequence: true);
    raw.add((micros: 1, sequence: 1, bytes: Uint8List(2)), 256, 196, {});
    await raw.stop();
    expect(raw.error, isNotNull);
    expect(dir.listSync(), isEmpty);
    expect(raw.start(connected: true, sequence: false), isTrue);
    add(0);
    await raw.stop();
    expect(raw.error, isNull);
  });
}
