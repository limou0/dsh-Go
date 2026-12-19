import 'dart:convert';
import 'dart:io';

import 'package:dsh_client/dsh_client.dart';
import 'package:test/test.dart';

void main() {
  test('acquireCookie exchanges a cookieless GET / 303 for the session cookie', () async {
    final seen = <HttpHeaders>[];
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(server.close);
    server.listen((request) async {
      seen.add(request.headers);
      if (request.uri.path == '/' && request.headers.value(HttpHeaders.cookieHeader) == null) {
        request.response.statusCode = HttpStatus.seeOther;
        request.response.headers.add(
          HttpHeaders.setCookieHeader,
          'dsh-auth-test=v1.payload.sig; Max-Age=60; Path=/; HttpOnly; SameSite=Strict',
        );
        request.response.headers.set(HttpHeaders.locationHeader, './');
        await request.response.close();
        return;
      }
      request.response.headers.contentType = ContentType.json;
      request.response.write(jsonEncode({'ok': true}));
      await request.response.close();
    });

    final connection = DshConnection(Uri.parse('http://127.0.0.1:${server.port}'));
    addTearDown(connection.close);
    final cookie = await connection.acquireCookie();

    expect(cookie.name, 'dsh-auth-test');
    expect(cookie.value, 'v1.payload.sig');
    expect(cookie.authority, '127.0.0.1:${server.port}');
    expect(connection.cookie, same(cookie));

    await connection.postJson('/api/example', {'x': 1});
    expect(seen.last.value(HttpHeaders.cookieHeader), 'dsh-auth-test=v1.payload.sig');
    expect(seen.last.value('origin'), isNull);
  });

  test('acquireCookie refuses a response that is not the gate redirect', () async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(server.close);
    server.listen((request) async {
      request.response.statusCode = HttpStatus.ok;
      await request.response.close();
    });

    final connection = DshConnection(Uri.parse('http://127.0.0.1:${server.port}'));
    addTearDown(connection.close);
    await expectLater(connection.acquireCookie(), throwsA(isA<DshHttpException>()));
  });

  test('acquireCookie refuses a redirect without a dsh-auth cookie', () async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(server.close);
    server.listen((request) async {
      request.response.statusCode = HttpStatus.seeOther;
      request.response.headers.set(HttpHeaders.locationHeader, './');
      await request.response.close();
    });

    final connection = DshConnection(Uri.parse('http://127.0.0.1:${server.port}'));
    addTearDown(connection.close);
    await expectLater(connection.acquireCookie(), throwsA(isA<DshProtocolException>()));
  });
}
