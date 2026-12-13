// 127.0.0.1 클라이언트는 환경 변수 프록시(HTTP_PROXY 등)를 쓰지 않는다 (DESIGN.md 7.1).
// 토큰이 실린 요청이 프록시로 새면 안 된다.

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:pitwall_app/api/client.dart';

void main() {
  final uri = Uri(scheme: 'http', host: loopbackHost, port: 4567, path: '/api/health');
  final ws = Uri(scheme: 'ws', host: loopbackHost, port: 4567, path: '/ws');
  const env = {'http_proxy': 'proxy.example:8080', 'HTTP_PROXY': 'proxy.example:8080', 'no_proxy': ''};

  test('환경 변수 프록시가 걸려도 loopback 클라이언트는 DIRECT', () {
    // 기본값(findProxyFromEnvironment)이라면 프록시로 간다.
    expect(HttpClient.findProxyFromEnvironment(uri, environment: env), contains('PROXY'));
    expect(loopbackFindProxy(uri), 'DIRECT');
    expect(loopbackFindProxy(ws), 'DIRECT');
  });

  test('loopbackHttpClient로 127.0.0.1에 바로 붙는다', () async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen((r) => r.response
      ..statusCode = HttpStatus.noContent
      ..close());
    final client = loopbackHttpClient(server.port);
    try {
      final req = await client.getUrl(Uri(scheme: 'http', host: loopbackHost, port: server.port, path: '/'));
      final res = await req.close();
      expect(res.statusCode, HttpStatus.noContent);
      final other = server.port == 4567 ? 4568 : 4567;
      await expectLater(() => client.getUrl(uri.replace(port: other)), throwsA(isA<HttpException>()));
    } finally {
      client.close(force: true);
      await server.close(force: true);
    }
  });
}
