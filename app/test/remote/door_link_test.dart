import 'dart:convert';
import 'dart:io';

import 'package:dsh_app/remote/door/door_host_config.dart';
import 'package:dsh_app/remote/door/door_link.dart';
import 'package:dsh_app/remote/link_status.dart';
import 'package:dsh_client/dsh_client.dart';
import 'package:flutter_test/flutter_test.dart';

class _DoorServer {
  _DoorServer(this.server);

  final HttpServer server;
  int gateHits = 0;
  int refused = 0;
  String good = 'v1.good.sig';

  String get baseUrl => 'http://127.0.0.1:${server.port}';

  static Future<_DoorServer> start() async {
    final door = _DoorServer(await HttpServer.bind(InternetAddress.loopbackIPv4, 0));
    door.server.listen(door._handle);
    return door;
  }

  Future<void> _handle(HttpRequest request) async {
    if (request.method == 'GET' && request.uri.path == '/') {
      gateHits++;
      request.response.statusCode = HttpStatus.seeOther;
      request.response.headers.add(
        HttpHeaders.setCookieHeader,
        'dsh-auth-test=$good; Max-Age=60; Path=/; HttpOnly; SameSite=Strict',
      );
      request.response.headers.set(HttpHeaders.locationHeader, './');
      await request.response.close();
      return;
    }
    if (request.uri.path == '/api/remote.mux') {
      if (request.headers.value(HttpHeaders.cookieHeader) != 'dsh-auth-test=$good') {
        refused++;
        request.response.statusCode = HttpStatus.unauthorized;
        await request.response.close();
        return;
      }
      final socket = await WebSocketTransformer.upgrade(request);
      socket.listen((raw) {
        final frame = jsonDecode(raw as String) as Map<String, Object?>;
        if (frame['type'] == 'open' && frame['endpoint'] == r'$events') {
          socket.add(
            jsonEncode({
              'type': 'item',
              'streamId': frame['streamId'],
              'value': {
                'type': 'ready',
                'clientId': 'door-1',
                'host': {'home': '/h'},
              },
            }),
          );
        }
      });
      return;
    }
    request.response.statusCode = HttpStatus.notFound;
    await request.response.close();
  }
}

void main() {
  test('normalizeDoorBaseUrl accepts bare host:port and refuses paths', () {
    expect(DoorHostConfig.normalizeDoorBaseUrl(' 100.68.5.23:2719/ '), 'http://100.68.5.23:2719');
    expect(DoorHostConfig.normalizeDoorBaseUrl('https://dsh.example.com/'), 'https://dsh.example.com');
    expect(DoorHostConfig.normalizeDoorBaseUrl('http://100.68.5.23:2719/api'), isNull);
    expect(DoorHostConfig.normalizeDoorBaseUrl('ftp://100.68.5.23'), isNull);
    expect(DoorHostConfig.normalizeDoorBaseUrl(''), isNull);
  });

  test('DoorHostLink mints a cookie on the 303 gate and brings the mux ready', () async {
    final door = await _DoorServer.start();
    addTearDown(door.server.close);
    DshCookie? saved;
    var cleared = 0;
    final link = DoorHostLink(
      config: DoorHostConfig(id: 'door-1', name: 'home', baseUrl: door.baseUrl),
      loadCookie: () async => null,
      saveCookie: (cookie) async => saved = cookie,
      clearCookie: () async => cleared++,
    );
    addTearDown(link.close);

    final client = await link.open();
    expect(client.mux.generation?.clientId, 'door-1');
    expect(link.status.phase, HostLinkPhase.connected);
    expect(door.gateHits, 1);
    expect(door.refused, 0);
    expect(saved?.name, 'dsh-auth-test');
    expect(saved?.value, 'v1.good.sig');
    expect(cleared, 0);
  });

  test('DoorHostLink replaces a stale saved cookie after a 401', () async {
    final door = await _DoorServer.start();
    addTearDown(door.server.close);
    DshCookie? saved;
    var cleared = 0;
    final stale = DshCookie(
      name: 'dsh-auth-test',
      value: 'v1.stale.sig',
      authority: '127.0.0.1:${door.server.port}',
      expiresAt: DateTime.now().add(const Duration(days: 1)),
    );
    final link = DoorHostLink(
      config: DoorHostConfig(id: 'door-1', name: 'home', baseUrl: door.baseUrl),
      loadCookie: () async => stale,
      saveCookie: (cookie) async => saved = cookie,
      clearCookie: () async => cleared++,
    );
    addTearDown(link.close);

    final client = await link.open();
    expect(client.mux.generation?.clientId, 'door-1');
    expect(link.status.phase, HostLinkPhase.connected);
    expect(door.refused, 1);
    expect(door.gateHits, 1);
    expect(cleared, 1);
    expect(saved?.value, 'v1.good.sig');
  });
}
