import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:t2s_thermal/capture/capture_service.dart';
import 'package:t2s_thermal/capture/csv_logger.dart';
import 'package:t2s_thermal/capture/live_server.dart';
import 'package:t2s_thermal/overlay/visible_camera.dart';
import 'package:t2s_thermal/probe/probe_controller.dart';

class _Controller implements ProbeController {
  @override
  final frameTick = ValueNotifier<int>(0);
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Camera extends VisibleCamera {
  @override
  Future<void> stop() async {}
}

class _Capture extends CaptureService {
  _Capture(super.controller, super.csv, super.camera);
  final _server = LiveServer(port: 0, page: () async => 'viewer');
  @override
  LiveServer get liveServer => _server;
}

void main() {
  test(
    'Origin compares host and normalized port and rejects malformed origins',
    () {
      const allowed = LiveServer.isOriginAllowed;
      expect(allowed(null, null), isTrue);
      expect(allowed(' ', null), isTrue);
      expect(allowed('http://192.0.2.1:8080', '192.0.2.1:8080'), isTrue);
      expect(allowed(' http://CAMERA.local/ ', 'camera.LOCAL:80'), isTrue);
      expect(allowed('http://[::1]:8080', '[::1]:8080'), isTrue);
      expect(allowed('https://camera.local', 'camera.local:443'), isTrue);
      expect(allowed('http://camera.local:80', 'camera.local'), isTrue);
      for (final origin in [
        'null',
        'https://camera.local',
        'http://other.local',
        'http://camera.local:8080',
        'file://camera.local',
        'ws://camera.local',
        'http://user@camera.local',
        'http://camera.local/path',
        'http://camera.local/../',
        'http://camera.local?x=1',
        'http://camera.local#fragment',
        'not a URI',
        'http://[::1',
      ]) {
        expect(allowed(origin, 'camera.local'), isFalse, reason: origin);
      }
      for (final host in [
        null,
        '',
        ' ',
        'camera.local/',
        'camera.local?x',
        'camera.local#x',
        'me@camera.local',
      ]) {
        expect(allowed('http://camera.local', host), isFalse, reason: host);
      }
    },
  );

  group('loopback live server', () {
    late LiveServer server;
    late HttpClient http;
    late String base;
    setUp(() async {
      server = LiveServer(port: 0, page: () async => '<html>viewer</html>');
      await server.start();
      base = 'http://127.0.0.1:${server.boundPort}';
      http = HttpClient()..findProxy = (_) => 'DIRECT';
    });
    tearDown(() async {
      http.close(force: true);
      await server.stop();
    });

    Future<({int code, String body, String? cache})> get(
      String path, {
      String? pin,
      String? origin,
      bool upgrade = false,
    }) async {
      final request = await http.getUrl(Uri.parse('$base$path'));
      if (pin != null) request.headers.set('X-ThermaLab-Pin', pin);
      if (origin != null) request.headers.set('Origin', origin);
      if (upgrade) {
        request.headers
          ..set('Connection', 'Upgrade')
          ..set('Upgrade', 'websocket')
          ..set('Sec-WebSocket-Key', base64Encode(List.filled(16, 1)))
          ..set('Sec-WebSocket-Version', '13');
      }
      final response = await request.close();
      return (
        code: response.statusCode,
        body: await utf8.decoder.bind(response).join(),
        cache: response.headers.value('cache-control'),
      );
    }

    Future<WebSocket> connect({
      String query = '',
      String? origin,
      String? pin,
    }) => WebSocket.connect(
      'ws://127.0.0.1:${server.boundPort}/ws$query',
      headers: {
        if (origin != null) 'Origin': origin,
        if (pin != null) 'X-ThermaLab-Pin': pin,
      },
      customClient: http,
    );

    test('pause reaches existing and new viewers until a fresh frame', () async {
      final first = StreamIterator(await connect());
      server.temperaturesPaused = () => true;
      server.pauseTemperatures();
      server.pauseTemperatures();
      final second = StreamIterator(await connect());
      for (final viewer in [first, second]) {
        expect(await viewer.moveNext(), isTrue);
        expect(jsonDecode(viewer.current as String)['c'], 'temperaturesPaused');
      }
      for (final client in server.clients) {
        client.sendFrame(Uint8List.fromList([42]));
      }
      server.pauseTemperatures();
      for (final viewer in [first, second]) {
        expect(await viewer.moveNext(), isTrue);
        expect(viewer.current, [42]);
        expect(await viewer.moveNext(), isTrue);
        expect(jsonDecode(viewer.current as String)['c'], 'temperaturesPaused');
        await viewer.cancel();
      }
    });

    test(
      'same origin and absent Origin upgrade, foreign origin gets 403 before PIN checks',
      () async {
        final first = await connect(origin: base);
        final second = await connect();
        final closed = Future.wait([first.drain<void>(), second.drain<void>()]);
        expect(server.viewerCount, 2);
        final status = await get('/status');
        expect(jsonDecode(status.body), {
          'pinRequired': false,
          'authorized': true,
        });
        server.setAccessPin('123456');
        expect(server.viewerCount, 0);
        await closed.timeout(const Duration(seconds: 3));
        final denied = await get(
          '/ws',
          origin: 'http://other.local',
          upgrade: true,
        );
        expect(denied.code, 403);
        expect(denied.body, 'Forbidden origin');
        expect((await get('/ws', origin: 'null')).code, 403);
        expect((await get('/ws', origin: base)).code, 400);
        expect(server.viewerCount, 0);
      },
    );

    test(
      'PIN protects both CSV endpoints and status discloses only authorization',
      () async {
        server.setAccessPin('123456');
        final page = await get('/');
        expect(page.code, 200);
        expect(page.body, '<html>viewer</html>');
        final status = await get('/status');
        expect(status.cache, 'no-store');
        expect(jsonDecode(status.body), {
          'pinRequired': true,
          'authorized': false,
        });
        expect(jsonDecode((await get('/status?pin=123456')).body), {
          'pinRequired': true,
          'authorized': true,
        });
        expect((await get('/csv', pin: '123456')).code, 404);
        int reads = 0;
        server.csvProvider = () async {
          reads++;
          return ('log.csv', 'log contents');
        };
        server.csvRowsProvider = (from) {
          reads++;
          return (
            'log.csv',
            [
              {'value': 25},
            ],
          );
        };
        for (final path in ['/csv', '/csvdata']) {
          final before = reads;
          for (final bad in [
            null,
            '',
            '12345',
            '1234567',
            '123455',
            '１２３４５６',
          ]) {
            final reply = await get(
              bad == null ? path : '$path?pin=${Uri.encodeQueryComponent(bad)}',
            );
            expect(reply.code, 401);
            expect(reply.body, 'PIN required');
          }
          expect((await get('$path?pin=123456', pin: 'wrong')).code, 401);
          expect(reads, before);
          for (final reply in [
            await get('$path?pin=123456'),
            await get(path, pin: '123456'),
          ]) {
            expect(reply.code, 200);
            expect(reply.cache, 'no-store');
            if (path == '/csv') {
              expect(reply.body, 'log contents');
            } else {
              expect(jsonDecode(reply.body)['rows'], [
                {'value': 25},
              ]);
            }
          }
        }
        server.setAccessPin('');
        expect(server.accessPin, isNull);
        expect((await get('/csv')).code, 200);
      },
    );

    test(
      'WebSocket PIN via query and header, rotation closes both sessions',
      () async {
        server.setAccessPin('123456');
        for (final path in ['/ws', '/ws?pin=000000']) {
          final reply = await get(path, upgrade: true, origin: base);
          expect(reply.code, 401);
          expect(reply.body, 'PIN required');
        }
        expect(server.hasViewers, isFalse);
        final a = await connect(query: '?pin=123456', origin: base);
        final b = await connect(pin: '123456');
        final closed = Future.wait([a.drain<void>(), b.drain<void>()]);
        server.setAccessPin('123456');
        expect(server.viewerCount, 2);
        final received = Completer<String>();
        server.onCommand = (command) async {
          received.complete(command['c'] as String);
          return null;
        };
        b.add('{"c":"test"}');
        expect(
          await received.future.timeout(const Duration(seconds: 3)),
          'test',
        );
        server.setAccessPin('654321');
        expect(server.hasViewers, isFalse);
        await closed.timeout(const Duration(seconds: 3));
        expect((await get('/ws?pin=123456', upgrade: true)).code, 401);
      },
    );

    test('PIN rotation invalidates an outstanding CSV read', () async {
      final started = Completer<void>();
      final pending = Completer<(String, String)?>();
      server.setAccessPin('000123');
      server.csvProvider = () {
        started.complete();
        return pending.future;
      };
      final response = get('/csv', pin: '000123');
      await started.future;
      server.setAccessPin('654321');
      pending.complete(('log.csv', 'private'));
      expect((await response).code, 401);
    });
  });

  test(
    'an immediate PIN choice survives preference loading and protects the first request',
    () async {
      SharedPreferences.setMockInitialValues({'streamPinEnabled': false});
      final controller = _Controller();
      final csv = CsvLogger(controller);
      final camera = _Camera();
      final service = _Capture(controller, csv, camera);
      final client = HttpClient()..findProxy = (_) => 'DIRECT';
      addTearDown(() {
        client.close(force: true);
        service.dispose();
        csv.dispose();
        camera.dispose();
        controller.frameTick.dispose();
      });
      final choice = service.setRequirePin(true);
      expect(await service.setStreaming(true), isNull);
      await choice;
      expect(service.requirePin, isTrue);
      final request = await client.getUrl(
        Uri.parse('http://127.0.0.1:${service.liveServer.boundPort}/csvdata'),
      );
      final response = await request.close();
      expect(response.statusCode, 401);
      await response.drain<void>();
      await service.setStreaming(false);
    },
  );

  test(
    'legacy streaming preference stays ignored; PIN exists only for an active stream',
    () async {
      SharedPreferences.setMockInitialValues({
        'streaming': true,
        'streamPinEnabled': true,
        'streamFps': 10,
        'remoteControl': true,
      });
      final controller = _Controller();
      final csv = CsvLogger(controller);
      final camera = _Camera();
      final service = _Capture(controller, csv, camera);
      addTearDown(() {
        service.dispose();
        csv.dispose();
        camera.dispose();
        controller.frameTick.dispose();
      });
      await service.preferencesLoaded;
      expect(service.streaming, isFalse);
      expect(service.liveServer.running, isFalse);
      expect(service.requirePin, isTrue);
      expect(service.streamFps, 10);
      expect(service.remoteControl, isTrue);
      expect(service.streamPin, isNull);
      final prefs = await SharedPreferences.getInstance();
      await prefs.remove('streaming');
      expect(await service.setStreaming(true), isNull);
      expect(service.streaming, isTrue);
      final first = service.streamPin;
      expect(first, matches(r'^[0-9]{6}$'));
      expect(service.liveServer.accessPin, first);
      expect(prefs.containsKey('streaming'), isFalse);
      service.regenerateStreamPin();
      expect(service.streamPin, isNot(first));
      expect(service.streamPin, matches(r'^[0-9]{6}$'));
      expect(service.liveServer.accessPin, service.streamPin);
      expect(await service.setStreaming(false), isNull);
      expect(service.streamPin, isNull);
      expect(service.liveServer.accessPin, isNull);
      expect(service.streamUrl, isNull);
      expect(prefs.containsKey('streaming'), isFalse);
      service.regenerateStreamPin();
      expect(service.streamPin, isNull);
      await service.setRequirePin(false);
      expect(await service.setStreaming(true), isNull);
      expect(service.liveServer.accessPin, isNull);
      await service.setRequirePin(true);
      expect(service.liveServer.accessPin, matches(r'^[0-9]{6}$'));
      await service.setRequirePin(false);
      expect(service.liveServer.accessPin, isNull);
      await service.setStreaming(false);
    },
  );
}
