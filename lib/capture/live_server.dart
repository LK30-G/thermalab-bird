import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

/// Serves the web viewer and talks to it over a WebSocket.
///
/// Server to browser: one binary message per frame,
/// `[uint32 LE header length][header JSON][pad to even][int16 LE grid]`.
/// The grid holds temperatures in 0.1 °C, sensor orientation, row-delta
/// coded (first value of a row absolute, then differences to the left
/// neighbour) so it compresses well. Pixels without a value are filled from
/// their neighbour and listed nowhere; they are rare.
/// The browser colours and annotates the image itself, so it stays sharp at
/// any size.
///
/// Browser to server: JSON commands (`{"c": "ack"}` after each drawn frame,
/// plus remote-control commands handed to [onCommand]).
class LiveServer {
  LiveServer({this.port = 8080, required this.page});

  final int port;

  /// HTML of the web viewer.
  final Future<String> Function() page;

  /// File name and content of the current CSV log, or null if none.
  Future<(String, String)?> Function()? csvProvider;

  /// Log name and table rows from the given index, for the live table.
  (String?, List<Map<String, Object?>>) Function(int from)? csvRowsProvider;

  /// Called for every command except "ack". Returns an optional message
  /// shown to that viewer.
  Future<String?> Function(Map<String, dynamic> command)? onCommand;

  HttpServer? _server;
  final Set<LiveClient> _clients = <LiveClient>{};

  int _generation = 0;
  String? _accessPin;
  String? get accessPin => _accessPin;
  int get boundPort => _server?.port ?? port;

  void setAccessPin(String? pin) {
    final next = pin == null || pin.isEmpty ? null : pin;
    if (next == _accessPin) return;
    _accessPin = next;
    if (next != null) _disconnectClients();
  }

  void _disconnectClients() {
    final clients = _clients.toList();
    _clients.clear();
    for (final client in clients) {
      unawaited(client.close());
    }
  }

  static bool _pinMatches(String expected, String? provided) {
    final a = utf8.encode(expected);
    final b = utf8.encode(provided ?? '');
    int difference = a.length ^ b.length;
    for (int i = 0; i < a.length; i++) {
      difference |= a[i] ^ (i < b.length ? b[i] : 0);
    }
    return difference == 0;
  }

  static String? _requestPin(HttpRequest request) {
    final values = request.headers['x-thermalab-pin'];
    if (values != null) return values.length == 1 ? values.single : null;
    return request.uri.queryParameters['pin'];
  }

  bool _authorized(HttpRequest request) {
    final expected = _accessPin;
    return expected == null || _pinMatches(expected, _requestPin(request));
  }

  static Future<void> _deny(
    HttpResponse response,
    int code,
    String message,
  ) async {
    response.persistentConnection = false;
    response.statusCode = code;
    response.write(message);
    await response.close();
  }

  static bool isOriginAllowed(String? origin, String? host) {
    if (origin == null || origin.trim().isEmpty) return true;
    if (host == null || host.trim().isEmpty) return false;
    final raw = origin.trim();
    if (raw == 'null') return false;
    final source = Uri.tryParse(raw);
    final target = Uri.tryParse('http://${host.trim()}');
    if (source == null ||
        target == null ||
        (source.scheme != 'http' && source.scheme != 'https') ||
        source.host.isEmpty ||
        source.userInfo.isNotEmpty ||
        (source.path.isNotEmpty && source.path != '/') ||
        source.hasQuery ||
        source.hasFragment ||
        target.host.isEmpty ||
        target.userInfo.isNotEmpty ||
        target.path.isNotEmpty ||
        target.hasQuery ||
        target.hasFragment) {
      return false;
    }
    // Uri normalizes dot segments and empty user info. Neither belongs in
    // a browser origin or a Host header.
    if (!RegExp(
          r'^https?://[^/@\\\s]+/?$',
          caseSensitive: false,
        ).hasMatch(raw) ||
        RegExp(r'[/@\\\s]').hasMatch(host.trim())) {
      return false;
    }
    final sourcePort = source.hasPort
        ? source.port
        : (source.scheme == 'https' ? 443 : 80);
    final targetPort = target.hasPort ? target.port : 80;
    return source.host.toLowerCase() == target.host.toLowerCase() &&
        sourcePort == targetPort;
  }

  bool get running => _server != null;
  bool Function()? temperaturesPaused;

  void pauseTemperatures() {
    for (final client in _clients) {
      client.pauseTemperatures();
    }
  }

  bool get hasViewers => _clients.isNotEmpty;
  int get viewerCount => _clients.length;
  Iterable<LiveClient> get clients => _clients;

  Future<void> start() async {
    if (_server != null) return;
    final generation = ++_generation;
    final HttpServer server = await HttpServer.bind(
      InternetAddress.anyIPv4,
      port,
      shared: true,
    );
    if (generation != _generation) {
      await server.close(force: true);
      return;
    }
    _server = server;
    server.listen((request) {
      if (generation != _generation) {
        unawaited(request.response.close());
        return;
      }
      unawaited(_handle(request));
    }, onError: (Object _) {});
  }

  Future<void> stop() async {
    _generation++;
    final server = _server;
    _server = null;
    _disconnectClients();
    await server?.close(force: true);
  }

  /// `http://WIFI-ADDRESS:PORT/`, or null when no network address exists.
  Future<String?> url() async {
    final List<NetworkInterface> interfaces = await NetworkInterface.list(
      type: InternetAddressType.IPv4,
    );
    InternetAddress? pick;
    for (final NetworkInterface i in interfaces) {
      for (final InternetAddress a in i.addresses) {
        if (a.isLoopback) continue;
        if (i.name.startsWith('wlan')) return 'http://${a.address}:$boundPort/';
        pick ??= a;
      }
    }
    return pick == null ? null : 'http://${pick.address}:$boundPort/';
  }

  Future<void> _handle(HttpRequest request) async {
    final HttpResponse r = request.response;
    try {
      final generation = _generation;
      final path = request.uri.path;
      if (path == '/ws') {
        final origins = request.headers['origin'];
        final hosts = request.headers[HttpHeaders.hostHeader];
        if ((origins != null && origins.length != 1) ||
            (hosts != null && hosts.length != 1) ||
            !isOriginAllowed(origins?.single, hosts?.single)) {
          return await _deny(r, HttpStatus.forbidden, 'Forbidden origin');
        }
        if (!WebSocketTransformer.isUpgradeRequest(request)) {
          r.statusCode = HttpStatus.badRequest;
          await r.close();
          return;
        }
      }
      r.headers.set(HttpHeaders.cacheControlHeader, 'no-store');
      if ((path == '/ws' || path == '/csv' || path == '/csvdata') &&
          !_authorized(request)) {
        return await _deny(r, HttpStatus.unauthorized, 'PIN required');
      }
      switch (path) {
        case '/status':
          r.headers.contentType = ContentType.json;
          r.write(
            jsonEncode({
              'pinRequired': _accessPin != null,
              'authorized': _authorized(request),
            }),
          );
          await r.close();
        case '/ws':
          // Compressed: the phone's Wi-Fi upload is the bottleneck, and the
          // row-delta temperature grid shrinks several times.
          final WebSocket socket = await WebSocketTransformer.upgrade(
            request,
            compression: CompressionOptions.compressionDefault,
          );
          // PIN or server state can change while the handshake is in flight.
          if (generation != _generation || !_authorized(request)) {
            await socket.close();
            return;
          }
          final LiveClient client = LiveClient(socket);
          _clients.add(client);
          if (temperaturesPaused?.call() == true) client.pauseTemperatures();
          socket.listen(
            (dynamic data) => _onMessage(client, data),
            onDone: () => _clients.remove(client),
            onError: (Object _) => _clients.remove(client),
            cancelOnError: true,
          );
        case '/csvdata':
          final int from =
              int.tryParse(request.uri.queryParameters['from'] ?? '') ?? 0;
          final (String?, List<Map<String, Object?>>) data =
              csvRowsProvider?.call(from) ??
              (null, const <Map<String, Object?>>[]);
          r.headers.contentType = ContentType.json;
          r.write(
            jsonEncode(<String, Object?>{
              'log': data.$1,
              'from': from,
              'rows': data.$2,
            }),
          );
          await r.close();
        case '/csv':
          final (String, String)? csv = await csvProvider?.call();
          if (generation != _generation || !_authorized(request)) {
            return await _deny(r, HttpStatus.unauthorized, 'PIN required');
          }
          if (csv == null) {
            r.statusCode = HttpStatus.notFound;
            r.write('No CSV log yet');
          } else {
            r.headers
              ..contentType = ContentType('text', 'csv', charset: 'utf-8')
              ..set(
                'Content-Disposition',
                'attachment; filename="${csv.$1}"',
              );
            r.write(csv.$2);
          }
          await r.close();
        case '/':
          r.headers.contentType = ContentType.html;
          r.write(await page());
          await r.close();
        default:
          r.statusCode = HttpStatus.notFound;
          await r.close();
      }
    } catch (_) {
      try {
        await r.close();
      } catch (_) {}
    }
  }

  Future<void> _onMessage(LiveClient client, dynamic data) async {
    if (!_clients.contains(client) || data is! String) return;
    final Object? decoded;
    try {
      decoded = jsonDecode(data);
    } catch (_) {
      return;
    }
    if (decoded is! Map<String, dynamic>) return;
    if (decoded['c'] == 'ack') {
      if (client.inFlight > 0) client.inFlight--;
      return;
    }
    final String? message = await onCommand?.call(decoded);
    if (message != null && _clients.contains(client)) {
      client.sendText(<String, Object>{'c': 'toast', 'msg': message});
    }
  }
}

class LiveClient {
  LiveClient(this.socket);

  final WebSocket socket;

  /// Frames sent but not yet confirmed by the viewer.
  int inFlight = 0;

  /// Up to this many frames may travel at once, which hides the network
  /// round trip without letting a slow viewer pile up a backlog.
  static const int maxInFlight = 2;

  bool get ready => inFlight < maxInFlight;

  /// Palette the viewer already has, so its colour table is sent once.
  String? paletteSent;

  bool _paused = false;

  void pauseTemperatures() {
    if (_paused) return;
    _paused = true;
    sendText({'c': 'temperaturesPaused'});
  }

  void sendFrame(Uint8List payload) {
    _paused = false;
    inFlight++;
    socket.add(payload);
  }

  void sendText(Map<String, Object> message) => socket.add(jsonEncode(message));

  Future<void> close() async {
    try {
      await socket.close();
    } catch (_) {}
  }
}

/// Converts a grid of temperatures in 1/50 °C (-32768 = no value) into
/// row-delta coded 0.1 °C values.
Int16List deltaEncodeTenths(Int16List fiftieths, int width) {
  final Int16List out = Int16List(fiftieths.length);
  for (int row = 0; row < fiftieths.length; row += width) {
    int previous = 0;
    for (int i = row; i < row + width; i++) {
      final int raw = fiftieths[i];
      final int v = raw == -32768 ? previous : (raw / 5).round();
      out[i] = i == row ? v : v - previous;
      previous = v;
    }
  }
  return out;
}

/// Packs header JSON and the temperature grid into one binary message.
Uint8List encodeFrame(Map<String, Object?> header, Int16List temps) {
  final Uint8List json = utf8.encode(jsonEncode(header));
  final int headerEnd = 4 + json.length;
  final int dataStart = headerEnd + (headerEnd.isOdd ? 1 : 0);
  final Uint8List out = Uint8List(dataStart + temps.lengthInBytes);
  ByteData.sublistView(out).setUint32(0, json.length, Endian.little);
  out.setRange(4, headerEnd, json);
  out.setRange(
    dataStart,
    out.length,
    temps.buffer.asUint8List(temps.offsetInBytes, temps.lengthInBytes),
  );
  return out;
}
