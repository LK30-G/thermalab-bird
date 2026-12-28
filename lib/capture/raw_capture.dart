import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';

typedef RawSample = ({int micros, int sequence, Uint8List bytes});
typedef RawResult = ({String path, int count});

/// RAW v1. All integers are little endian. A .raw is exactly one UVC
/// payload (width * height * 2 bytes, including all telemetry rows).
/// A .rawseq starts with ASCII TBR1, u16 width, u16 height. Until EOF:
/// i64 UTC Unix microseconds (host receipt), i64 UVC sequence, u32 byte
/// length, then the untouched payload. The sibling stem.json supplies
/// dimensions, protocol, settings, frame count and a per-frame index.
/// Xtherm image words precede four metadata rows. Tiny1-C temperatures
/// occupy the lower half. The stream has no padding or native structs.
class RawCapture extends ChangeNotifier {
  RawCapture({Future<Directory> Function()? directory})
    : _directory = directory ?? _external;

  static Future<Directory> _external() async {
    final base = await getExternalStorageDirectory();
    if (base == null) throw FileSystemException('External storage unavailable');
    return Directory('${base.path}/raw');
  }

  static const limit = 150;
  static const duration = Duration(seconds: 5);
  final Future<Directory> Function() _directory;
  StreamController<_Entry>? _input;
  Future<void>? _writing;
  Timer? _timer;
  final _clock = Stopwatch();
  int _count = 0;
  bool _sequence = false;
  bool _disposed = false;
  bool get busy => _writing != null;
  bool get accepting => _input != null;
  bool get recording => _sequence && accepting;
  RawResult? last;
  String? error;

  bool start({required bool connected, required bool sequence}) {
    if (_disposed || busy || !connected) return false;
    error = null;
    _count = 0;
    _sequence = sequence;
    final input = _input = StreamController<_Entry>();
    _clock
      ..reset()
      ..start();
    _timer = Timer(sequence ? duration : const Duration(seconds: 1), stop);
    _writing = _save(input.stream, sequence);
    notifyListeners();
    return true;
  }

  // The caller supplies a fresh, owned UVC buffer. Never retain more than
  // one bounded clip even if external storage stops accepting writes.
  void add(RawSample sample, int width, int height, Map<String, Object?> meta) {
    if (!accepting) return;
    if (_clock.elapsed >= duration) {
      unawaited(stop());
      return;
    }
    _input!.add((sample: sample, width: width, height: height, meta: meta));
    _count++;
    if (!_sequence || _count >= limit) unawaited(stop());
  }

  Future<void> stop() {
    _timer?.cancel();
    _clock.stop();
    final input = _input;
    _input = null;
    if (input != null) {
      unawaited(input.close());
      if (!_disposed) notifyListeners();
    }
    return _writing ?? Future.value();
  }

  @override
  void dispose() {
    _disposed = true;
    unawaited(stop());
    super.dispose();
  }

  Future<void> _save(Stream<_Entry> frames, bool sequence) async {
    File? data, index;
    try {
      final dir = await _directory();
      await dir.create(recursive: true);
      final stem =
          '${dir.path}/thermal_${DateTime.now().microsecondsSinceEpoch}';
      data = File('$stem.${sequence ? "rawseq" : "raw"}');
      index = File('$stem.json');
      final entries = <Map<String, Object?>>[];
      int width = 0, height = 0;
      final out = await data.open(mode: FileMode.write);
      try {
        await for (final e in frames) {
          if (entries.isEmpty) {
            width = e.width;
            height = e.height;
            if (sequence) {
              final header = ByteData(8)
                ..setUint32(0, 0x54425231)
                ..setUint16(4, width, Endian.little)
                ..setUint16(6, height, Endian.little);
              await out.writeFrom(header.buffer.asUint8List());
            }
          }
          final f = e.sample;
          if (e.width != width ||
              e.height != height ||
              width <= 0 ||
              height <= 0 ||
              f.bytes.length != width * height * 2) {
            throw const FormatException('RAW frame dimensions');
          }
          if (sequence) {
            final row = ByteData(20)
              ..setInt64(0, f.micros, Endian.little)
              ..setInt64(8, f.sequence, Endian.little)
              ..setUint32(16, f.bytes.length, Endian.little);
            await out.writeFrom(row.buffer.asUint8List());
          }
          await out.writeFrom(f.bytes);
          entries.add({'utcUs': f.micros, 'sequence': f.sequence, ...e.meta});
        }
        await out.flush();
      } finally {
        await out.close();
      }
      if (entries.isEmpty) throw StateError('No RAW frame');
      await _writeIndex(index.path, {
        'version': 1,
        'width': width,
        'height': height,
        'count': entries.length,
        'frames': entries,
      });
      last = (path: data.path, count: entries.length);
    } catch (e) {
      error = e.toString();
      for (final file in [data, index]) {
        try {
          if (file != null && await file.exists()) await file.delete();
        } on FileSystemException {
          /* Preserve the original failure. */
        }
      }
    } finally {
      _timer?.cancel();
      _clock.stop();
      unawaited(_input?.close());
      _input = null;
      _writing = null;
      if (!_disposed) notifyListeners();
    }
  }

  static Future<void> _writeIndex(String path, Map<String, Object?> value) =>
      Isolate.run(() async {
        await File(path).writeAsString(jsonEncode(value), flush: true);
      });

  static Future<List<RawSample>> read(File file) async {
    const bad = FormatException('Invalid RAW file or index');
    final seq = file.path.endsWith('.rawseq');
    if (!seq && !file.path.endsWith('.raw')) throw bad;
    final json = jsonDecode(
      await File(
        '${file.path.substring(0, file.path.lastIndexOf("."))}.json',
      ).readAsString(),
    );
    if (json is! Map ||
        json['version'] != 1 ||
        json['width'] is! int ||
        json['height'] is! int ||
        json['frames'] is! List) {
      throw bad;
    }
    final int w = json['width'], h = json['height'];
    final List entries = json['frames'];
    if (w < 1 ||
        h < 1 ||
        w > 65535 ||
        h > 65535 ||
        entries.isEmpty ||
        entries.length > limit ||
        entries.length != json['count'] ||
        (!seq && entries.length != 1)) {
      throw bad;
    }
    final size = w * h * 2;
    final bytes = await file.readAsBytes();
    if (bytes.length != (seq ? 8 + (20 + size) * entries.length : size)) {
      throw bad;
    }
    final data = ByteData.sublistView(bytes);
    if (seq &&
        (data.getUint32(0) != 0x54425231 ||
            data.getUint16(4, Endian.little) != w ||
            data.getUint16(6, Endian.little) != h)) {
      throw bad;
    }
    var offset = seq ? 8 : 0;
    final result = <RawSample>[];
    for (final entry in entries) {
      if (entry is! Map || entry['utcUs'] is! int || entry['sequence'] is! int) {
        throw bad;
      }
      final int time = entry['utcUs'], number = entry['sequence'];
      if (seq) {
        if (data.getInt64(offset, Endian.little) != time ||
            data.getInt64(offset + 8, Endian.little) != number ||
            data.getUint32(offset + 16, Endian.little) != size) {
          throw bad;
        }
        offset += 20;
      }
      result.add((
        micros: time,
        sequence: number,
        bytes: Uint8List.sublistView(bytes, offset, offset + size),
      ));
      offset += size;
    }
    return result;
  }
}

typedef _Entry = ({
  RawSample sample,
  int width,
  int height,
  Map<String, Object?> meta,
});
